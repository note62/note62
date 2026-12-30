import Foundation

/// Whether an address found in a page may be asked for a picture (docs/10, #1560): only `https` on a public host, so a
/// page cannot make the app talk to the device itself or to the local network.
///
/// The name is resolved here and once more by `URLSession`, which cannot be told the checked address: a server that
/// changes its answer in between gets one request through. Its answer is stored only when it is a picture.
enum PublicHost {
    typealias Resolver = @Sendable (String) async -> [IPAddress]

    enum IPAddress: Equatable, Sendable {
        case v4([UInt8])
        case v6([UInt8])
    }

    static func allows(_ url: URL, resolve: Resolver = resolve) async -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host(percentEncoded: false)?.lowercased(),
            !host.isEmpty, url.user() == nil
        else { return false }
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        let localNames = ["localhost", "local", "internal", "lan", "home.arpa"]
        guard !localNames.contains(where: { name == $0 || name.hasSuffix("." + $0) }) else { return false }
        // Every address counts: the system may take any of them. A literal address resolves to itself.
        let addresses = await resolve(name)
        return !addresses.isEmpty && addresses.allSatisfy(isPublic)
    }

    static func isPublic(_ address: IPAddress) -> Bool {
        switch address {
        case .v4(let bytes): isPublicV4(bytes)
        case .v6(let bytes): isPublicV6(bytes)
        }
    }

    private static func isPublicV4(_ b: [UInt8]) -> Bool {
        guard b.count == 4 else { return false }
        switch (b[0], b[1]) {
        case (0, _), (10, _), (127, _), (224..., _): return false  // this network, private, loopback, multicast on
        case (100, 64...127), (169, 254), (172, 16...31), (192, 168), (198, 18...19): return false
        case (192, 0): return b[2] != 0
        default: return true
        }
    }

    private static func isPublicV6(_ b: [UInt8]) -> Bool {
        guard b.count == 16 else { return false }
        // Forms that carry an IPv4 address: mapped, NAT64 (an IPv6-only mobile network) and 6to4.
        let mapped: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF]
        let nat64: [UInt8] = [0, 0x64, 0xFF, 0x9B, 0, 0, 0, 0, 0, 0, 0, 0]
        if b.starts(with: mapped) || b.starts(with: nat64) { return isPublicV4(Array(b[12...])) }
        if b.starts(with: [0x20, 0x02]) { return isPublicV4(Array(b[2..<6])) }
        // Global unicast only (so no loopback, link-local, unique local or multicast), without Teredo.
        return b[0] & 0xE0 == 0x20 && !b.starts(with: [0x20, 0x01, 0, 0])
    }

    /// The addresses of `host`; empty when there are none, or when the task is cancelled (the system call cannot be).
    @Sendable static func resolve(_ host: String) async -> [IPAddress] {
        let answer = Answer()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                answer.wait(continuation)
                DispatchQueue.global(qos: .utility).async { answer.give(lookUp(host)) }
            }
        } onCancel: {
            answer.give([])
        }
    }

    private static func lookUp(_ host: String) -> [IPAddress] {
        var hints = addrinfo()
        hints.ai_flags = AI_DEFAULT
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0 else { return [] }
        defer { freeaddrinfo(list) }
        var found: [IPAddress] = []
        var next = list
        while let info = next?.pointee {
            next = info.ai_next
            guard let address = info.ai_addr else { continue }
            if info.ai_family == AF_INET {
                address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    found.append(.v4(withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) }))
                }
            } else if info.ai_family == AF_INET6 {
                address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    found.append(.v6(withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) }))
                }
            }
        }
        return found
    }

    /// The first answer wins: the system's, or the empty one of a cancelled task.
    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<[IPAddress], Never>?
        private var early: [IPAddress]?
        private var isGiven = false

        func wait(_ continuation: CheckedContinuation<[IPAddress], Never>) {
            let early = lock.withLock { () -> [IPAddress]? in
                if self.early == nil { self.continuation = continuation }
                return self.early
            }
            if let early { continuation.resume(returning: early) }
        }

        func give(_ addresses: [IPAddress]) {
            let waiting = lock.withLock { () -> CheckedContinuation<[IPAddress], Never>? in
                guard !isGiven else { return nil }
                isGiven = true
                if continuation == nil { early = addresses }
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(returning: addresses)
        }
    }
}
