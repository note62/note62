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
    /// the same address as the IPv4 one; a network in that form (`::ffff:10.0.0.0/104`) is the IPv4 network of its
    /// last 32 bits (a prefix shorter than 96 would reach beyond IPv4 and is refused).
    init?(parsing text: String) {
        let parts = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard let bytes = IPNetwork.address(String(parts[0])) else { return nil }
        var length = bytes.count * 8
        if parts.count == 2 {
            guard let number = Int(parts[1]), number >= 0 else { return nil }
            let mapped = IPNetwork.isMapped(String(parts[0]))
            let converted = mapped ? number - 96 : number
            guard converted >= 0, converted <= length else { return nil }
            length = converted
        }
        self.bytes = bytes
        prefixLength = length
    }

    private static func isMapped(_ text: String) -> Bool {
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, text, &v6) == 1 else { return false }
        let raw = withUnsafeBytes(of: &v6) { Array($0) }
        return raw[0..<10].allSatisfy { $0 == 0 } && raw[10] == 0xff && raw[11] == 0xff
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
    /// left are whatever the client wrote. The first address from the right that is not a trusted proxy is the client.
    /// From anyone else the header is ignored and the client is the connection, so the header cannot be used to dodge
    /// the limits; likewise an entry that is not an address (`unknown`) leaves the proxy as the client. Clients that
    /// share a key are not shut out by it: a valid secret passes a lockout.
    func resolve(peer: String?, forwardedFor values: [String]) -> String {
        guard let peer, let peerBytes = IPNetwork.address(peer) else { return "unknown" }
        let entries = values.flatMap { $0.split(separator: ",") }.map { $0.trimmingCharacters(in: .whitespaces) }
        guard !entries.isEmpty, isTrustedProxy(peerBytes) else { return Self.key(peerBytes) }
        for entry in entries.reversed() {
            guard let bytes = Self.forwardedAddress(entry) else { return Self.key(peerBytes) }
            if proxies.contains(where: { $0.contains(bytes) }) { continue }
            return Self.key(bytes)
        }
        return Self.key(peerBytes)
    }

    func isTrustedProxy(_ address: [UInt8]) -> Bool {
        proxies.contains { $0.contains(address) }
    }

    func isTrustedProxy(peer: String?) -> Bool {
        peer.flatMap(IPNetwork.address).map(isTrustedProxy) ?? false
    }

    /// An address as proxies write it: `1.2.3.4`, `1.2.3.4:5678`, `2001:db8::1`, `[2001:db8::1]` or `[2001:db8::1]:5678`.
    static func forwardedAddress(_ entry: String) -> [UInt8]? {
        if entry.hasPrefix("["), let close = entry.firstIndex(of: "]") {
            let rest = entry[entry.index(after: close)...]
            guard rest.isEmpty || (rest.hasPrefix(":") && Int(rest.dropFirst()) != nil) else { return nil }
            return IPNetwork.address(String(entry[entry.index(after: entry.startIndex)..<close]))
        }
        let colons = entry.filter { $0 == ":" }.count
        if colons == 1, let colon = entry.firstIndex(of: ":"), Int(entry[entry.index(after: colon)...]) != nil {
            return IPNetwork.address(String(entry[..<colon]))
        }
        return IPNetwork.address(entry)
    }

    /// The text that stands for the client in the tables: IPv6 clients are told apart by their /64 network, since
    /// one of them has a whole network of addresses and could otherwise start a new table entry with each request.
    static func key(_ bytes: [UInt8]) -> String {
        if bytes.count == 4 { return bytes.map(String.init).joined(separator: ".") }
        return "v6:" + bytes[0..<8].map { String(format: "%02x", $0) }.joined()
    }
}

/// The limits (docs/13, "Omezení počtu požadavků"): a bucket of requests per token or feed, and a table of wrong
/// secrets per client. Both tables are bounded, so a flood of different clients cannot grow the memory. Time is the
/// monotonic clock (seconds), so a change of the system time neither opens nor closes a lockout.
final class RateLimiter: @unchecked Sendable {
    /// The most entries either table keeps.
    static let maxEntries = 10_000
    /// A full table is cleaned at most this often (seconds); between cleanings a new client is not tracked on its own.
    static let sweepInterval: TimeInterval = 5
    /// The shared entry of the clients that do not fit in a full table. Their wrong secrets are counted together, so
    /// filling the table does not give an attacker unlimited guesses. It does not count toward `maxEntries`.
    static let overflowKey = "overflow"

    private struct Bucket {
        var level: Double
        var updated: TimeInterval
    }

    private struct Failures {
        var count: Int
        var windowStart: TimeInterval
        var lockedUntil: TimeInterval?
    }

    private let configuration: RateLimitConfiguration
    private let lock = NSLock()
    private var buckets: [String: Bucket] = [:]
    private var failures: [String: Failures] = [:]
    private var lastBucketSweep = -TimeInterval.infinity
    private var lastFailureSweep = -TimeInterval.infinity
    private let maxEntries: Int

    init(configuration: RateLimitConfiguration, maxEntries: Int = RateLimiter.maxEntries) {
        self.configuration = configuration
        self.maxEntries = maxEntries
    }

    /// Seconds on a clock that only goes forward.
    static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Takes one request from the bucket `key`, which holds `perMinute` requests and fills at that rate. Nil when the
    /// request may go on, else the seconds after which one may.
    func take(_ key: String, perMinute: Int, now: TimeInterval = RateLimiter.now()) -> Int? {
        guard perMinute > 0 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        let capacity = Double(perMinute)
        let rate = capacity / 60
        var bucket = buckets[key] ?? Bucket(level: capacity, updated: now)
        bucket.level = min(capacity, bucket.level + max(0, now - bucket.updated) * rate)
        bucket.updated = now
        var answer: Int?
        if bucket.level >= 1 {
            bucket.level -= 1
        } else {
            answer = Int(((1 - bucket.level) / rate).rounded(.up))
        }
        if buckets[key] != nil || makeRoomForBucket(now: now) { buckets[key] = bucket }
        return answer
    }

    /// Seconds a client is still refused after too many wrong secrets, or nil.
    func lockedOut(_ client: String, now: TimeInterval = RateLimiter.now()) -> Int? {
        guard configuration.failedLogins > 0 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        // A client that is not in the table is judged by the shared entry of the untracked ones.
        guard let until = (failures[client] ?? failures[Self.overflowKey])?.lockedUntil, until > now else {
            return nil
        }
        return max(1, Int((until - now).rounded(.up)))
    }

    /// Counts a wrong secret of a client. True when it was the one that locked the client out.
    @discardableResult
    func recordFailure(_ client: String, now: TimeInterval = RateLimiter.now()) -> Bool {
        guard configuration.failedLogins > 0 else { return false }
        lock.lock()
        defer { lock.unlock() }
        var key = client
        if failures[key] == nil, !makeRoomForClient(now: now) { key = Self.overflowKey }
        var entry = failures[key] ?? Failures(count: 0, windowStart: now)
        if let until = entry.lockedUntil, until > now { return false }
        let windowOver = now - entry.windowStart > Double(configuration.failedLoginWindowSeconds)
        if windowOver || entry.lockedUntil != nil {
            entry = Failures(count: 0, windowStart: now)
        }
        entry.count += 1
        var locked = false
        if entry.count >= configuration.failedLogins {
            entry.lockedUntil = now + Double(configuration.lockoutSeconds)
            locked = true
        }
        failures[key] = entry
        return locked
    }

    /// Entries held now (for the tests and the metrics).
    var tracked: (buckets: Int, clients: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (buckets.count, trackedClients)
    }

    // Called with the lock held. A full table is cleaned at most every `sweepInterval` seconds.

    private func makeRoomForBucket(now: TimeInterval) -> Bool {
        guard buckets.count >= maxEntries else { return true }
        guard now - lastBucketSweep >= Self.sweepInterval else { return false }
        lastBucketSweep = now
        // A bucket that has filled up again is the same as no bucket.
        for key in buckets.filter({ now - $0.value.updated > 120 }).keys { buckets[key] = nil }
        return buckets.count < maxEntries
    }

    /// The clients in the table, without the shared entry.
    private var trackedClients: Int {
        failures.count - (failures[Self.overflowKey] == nil ? 0 : 1)
    }

    /// A full table that was cleaned a moment ago has no room (the cleaning is a pass over the table, which must not
    /// happen with every request of a flood); the client is then counted in the shared entry.
    private func makeRoomForClient(now: TimeInterval) -> Bool {
        guard trackedClients >= maxEntries else { return true }
        guard now - lastFailureSweep >= Self.sweepInterval else { return false }
        lastFailureSweep = now
        let window = Double(configuration.failedLoginWindowSeconds)
        let done = failures.filter { now - $0.value.windowStart > window && ($0.value.lockedUntil ?? -1) <= now }
        for key in done.keys { failures[key] = nil }
        return trackedClients < maxEntries
    }
}
