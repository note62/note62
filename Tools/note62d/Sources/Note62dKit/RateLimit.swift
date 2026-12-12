import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// An IP address or a network (`10.0.0.0/8`, `fd00::/8`) as bytes, for the list of trusted proxies.
struct IPNetwork: Equatable, Sendable {
    let bytes: [UInt8]
    let prefixLength: Int

    /// Nil when the text is not an address or a network. An IPv4 address in the IPv6 form (`::ffff:10.0.0.1`) is
    /// the same address as the IPv4 one.
    init?(parsing text: String) {
        let parts = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard let bytes = IPNetwork.address(String(parts[0])) else { return nil }
        var length = bytes.count * 8
        if parts.count == 2 {
            guard let number = Int(parts[1]), number >= 0, number <= length else { return nil }
            length = number
        }
        self.bytes = bytes
        prefixLength = length
    }

    /// The bytes of an address (4 or 16), nil for anything else.
    static func address(_ text: String) -> [UInt8]? {
        var v4 = in_addr()
        if inet_pton(AF_INET, text, &v4) == 1 {
            return withUnsafeBytes(of: &v4) { Array($0) }
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, text, &v6) == 1 {
            let raw = withUnsafeBytes(of: &v6) { Array($0) }
            // ::ffff:a.b.c.d is a.b.c.d.
            if raw[0..<10].allSatisfy({ $0 == 0 }) && raw[10] == 0xff && raw[11] == 0xff { return Array(raw[12...]) }
            return raw
        }
        return nil
    }

    func contains(_ address: [UInt8]) -> Bool {
        guard address.count == bytes.count else { return false }
        let whole = prefixLength / 8
        guard address[0..<whole] == bytes[0..<whole] else { return false }
        let rest = prefixLength % 8
        guard rest > 0 else { return true }
        let mask = UInt8(truncatingIfNeeded: 0xff << (8 - rest))
        return address[whole] & mask == bytes[whole] & mask
    }
}

/// Which address a request comes from, for the limits that count per client.
struct ClientAddress: Sendable {
    let proxies: [IPNetwork]

    init(trustedProxies: [String]) {
        proxies = trustedProxies.compactMap(IPNetwork.init(parsing:))
    }

    /// The client behind the connection `peer`. `X-Forwarded-For` is believed only when the connection comes from a
    /// trusted proxy, and then read from its right end: every proxy appends the address it saw, so the entries on the
    /// left are whatever the client wrote. The first address from the right that is not a trusted proxy is the
    /// client. Anyone else's header is ignored (a client could write anything in it).
    func resolve(peer: String?, forwardedFor values: [String]) -> String {
        guard let peer, let peerBytes = IPNetwork.address(peer) else { return "unknown" }
        guard !proxies.isEmpty, proxies.contains(where: { $0.contains(peerBytes) }) else { return Self.key(peerBytes) }
        let entries = values.flatMap { $0.split(separator: ",") }.map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        for entry in entries.reversed() {
            guard let bytes = IPNetwork.address(entry) else { break }
            if proxies.contains(where: { $0.contains(bytes) }) { continue }
            return Self.key(bytes)
        }
        return Self.key(peerBytes)
    }

    /// The text that stands for the client in the tables: IPv6 clients are told apart by their /64 network, since
    /// one of them has a whole network of addresses and could otherwise start a new table entry with each request.
    static func key(_ bytes: [UInt8]) -> String {
        if bytes.count == 4 { return bytes.map(String.init).joined(separator: ".") }
        return "v6:" + bytes[0..<8].map { String(format: "%02x", $0) }.joined()
    }
}

/// The limits (docs/13, "Omezení počtu požadavků"): a bucket of requests per token or feed, and a table of wrong
/// secrets per client. Both tables are bounded, so a flood of different clients cannot grow the memory.
final class RateLimiter: @unchecked Sendable {
    /// The most entries either table keeps; over it the oldest go.
    static let maxEntries = 10_000

    private struct Bucket {
        var level: Double
        var updated: Date
    }

    private struct Failures {
        var count: Int
        var windowStart: Date
        var lockedUntil: Date?
    }

    private let configuration: RateLimitConfiguration
    private let lock = NSLock()
    private var buckets: [String: Bucket] = [:]
    private var failures: [String: Failures] = [:]
    private let maxEntries: Int

    init(configuration: RateLimitConfiguration, maxEntries: Int = RateLimiter.maxEntries) {
        self.configuration = configuration
        self.maxEntries = maxEntries
    }

    /// Takes one request from the bucket `key`, which holds `perMinute` requests and fills at that rate. Nil when the
    /// request may go on, else the seconds after which one may.
    func take(_ key: String, perMinute: Int, now: Date = Date()) -> Int? {
        guard perMinute > 0 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        let capacity = Double(perMinute)
        let rate = capacity / 60
        var bucket = buckets[key] ?? Bucket(level: capacity, updated: now)
        bucket.level = min(capacity, bucket.level + max(0, now.timeIntervalSince(bucket.updated)) * rate)
        bucket.updated = now
        defer {
            if buckets[key] == nil, buckets.count >= maxEntries { evictBuckets(now: now) }
            buckets[key] = bucket
        }
        if bucket.level >= 1 {
            bucket.level -= 1
            return nil
        }
        return Int(((1 - bucket.level) / rate).rounded(.up))
    }

    /// Seconds a client is still refused after too many wrong secrets, or nil.
    func lockedOut(_ client: String, now: Date = Date()) -> Int? {
        guard configuration.failedLogins > 0 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let until = failures[client]?.lockedUntil, until > now else { return nil }
        return max(1, Int(until.timeIntervalSince(now).rounded(.up)))
    }

    /// Counts a wrong secret of a client. True when it was the one that locked the client out.
    @discardableResult
    func recordFailure(_ client: String, now: Date = Date()) -> Bool {
        guard configuration.failedLogins > 0 else { return false }
        lock.lock()
        defer { lock.unlock() }
        var entry = failures[client] ?? Failures(count: 0, windowStart: now)
        if let until = entry.lockedUntil, until > now { return false }
        let windowOver = now.timeIntervalSince(entry.windowStart) > Double(configuration.failedLoginWindowSeconds)
        if windowOver || entry.lockedUntil != nil {
            entry = Failures(count: 0, windowStart: now)
        }
        entry.count += 1
        var locked = false
        if entry.count >= configuration.failedLogins {
            entry.lockedUntil = now.addingTimeInterval(Double(configuration.lockoutSeconds))
            locked = true
        }
        if failures[client] == nil, failures.count >= maxEntries {
            evictFailures(now: now)
            // Everyone held is locked out: the new client is not tracked, the table never grows past its bound.
            guard failures.count < maxEntries else { return false }
        }
        failures[client] = entry
        return locked
    }

    /// Entries held now (for the tests and the metrics).
    var tracked: (buckets: Int, clients: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (buckets.count, failures.count)
    }

    // The tables are small and a full table is rare, so a pass over them is fine.

    private func evictBuckets(now: Date) {
        // A bucket that has filled up again is the same as no bucket.
        let idle = buckets.filter { now.timeIntervalSince($0.value.updated) > 120 }.keys
        for key in idle { buckets[key] = nil }
        if buckets.count >= maxEntries, let oldest = buckets.min(by: { $0.value.updated < $1.value.updated })?.key {
            buckets[oldest] = nil
        }
    }

    private func evictFailures(now: Date) {
        let window = Double(configuration.failedLoginWindowSeconds)
        let done = failures.filter {
            now.timeIntervalSince($0.value.windowStart) > window && ($0.value.lockedUntil ?? .distantPast) <= now
        }.keys
        for key in done { failures[key] = nil }
        let open = failures.filter { ($0.value.lockedUntil ?? .distantPast) <= now }
        let oldest = open.min { $0.value.windowStart < $1.value.windowStart }?.key
        if failures.count >= maxEntries, let oldest { failures[oldest] = nil }
    }
}
