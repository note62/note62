import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import MCPKit
import Testing
import VaultKit

@testable import Note62dKit

// Limits of requests and of failed logins, and the calendar feeds with their authentication (docs/13).

// MARK: Limits

struct RateLimiterTests {
    @Test func aBucketHoldsItsLimitAndFillsAgain() {
        let limiter = RateLimiter(configuration: RateLimitConfiguration())
        let start = TimeInterval(1_000_000)
        for _ in 0..<60 { #expect(limiter.take("a", perMinute: 60, now: start) == nil) }
        #expect(limiter.take("a", perMinute: 60, now: start) == 1)
        #expect(limiter.take("b", perMinute: 60, now: start) == nil)
        #expect(limiter.take("a", perMinute: 60, now: (start + 1.1)) == nil)
        #expect(limiter.take("a", perMinute: 60, now: (start + 1.1)) != nil)
        #expect(limiter.take("a", perMinute: 0, now: start) == nil)
    }

    @Test func wrongSecretsLockAClientOutForAWhile() {
        var configuration = RateLimitConfiguration()
        configuration.failedLogins = 3
        configuration.failedLoginWindowSeconds = 100
        configuration.lockoutSeconds = 50
        let limiter = RateLimiter(configuration: configuration)
        let start = TimeInterval(1_000_000)
        #expect(!limiter.recordFailure("x", now: start))
        #expect(!limiter.recordFailure("x", now: (start + 1)))
        #expect(limiter.lockedOut("x", now: (start + 2)) == nil)
        #expect(limiter.recordFailure("x", now: (start + 2)))
        #expect(limiter.lockedOut("x", now: (start + 3)) == 49)
        #expect(limiter.lockedOut("y", now: (start + 3)) == nil)
        #expect(limiter.lockedOut("x", now: (start + 60)) == nil)
        // Failures that are far apart never add up.
        #expect(!limiter.recordFailure("z", now: start))
        #expect(!limiter.recordFailure("z", now: (start + 101)))
        #expect(!limiter.recordFailure("z", now: (start + 202)))
        #expect(limiter.lockedOut("z", now: (start + 203)) == nil)
    }

    @Test func aFullTableDoesNotGiveUnlimitedGuesses() {
        var configuration = RateLimitConfiguration()
        configuration.failedLogins = 3
        let limiter = RateLimiter(configuration: configuration, maxEntries: 5)
        let start = TimeInterval(1_000_000)
        // An attacker keeps the table full with clients that each fail once (their entries are not over yet).
        for number in 0..<5 { #expect(!limiter.recordFailure("held-\(number)", now: start)) }
        // Whoever does not fit is counted together, so the guesses of all of them add up to the limit.
        #expect(!limiter.recordFailure("new-1", now: start))
        #expect(!limiter.recordFailure("new-2", now: start))
        #expect(limiter.recordFailure("new-3", now: start))
        #expect(limiter.lockedOut("new-4", now: start + 1) != nil)
        #expect(limiter.lockedOut("held-0", now: start + 1) == nil)
        #expect(limiter.tracked.clients == 5)
        // The shared entry ends like any other.
        #expect(limiter.lockedOut("new-4", now: start + 1000) == nil)
    }

    @Test func theTablesNeverGrowPastTheirBound() {
        var configuration = RateLimitConfiguration()
        configuration.failedLogins = 1
        let limiter = RateLimiter(configuration: configuration, maxEntries: 50)
        let start = TimeInterval(1_000_000)
        for number in 0..<500 {
            _ = limiter.take("token-\(number)", perMinute: 10, now: (start + Double(number)))
            // Everyone who is held is locked out, so nothing can be dropped: the new client is simply not tracked.
            _ = limiter.recordFailure("client-\(number)", now: start)
        }
        let tracked = limiter.tracked
        #expect(tracked.buckets <= 50)
        #expect(tracked.clients <= 50)
    }
}

struct ClientAddressTests {
    @Test func theHeaderOfAnyoneButATrustedProxyIsIgnored() {
        let none = ClientAddress(trustedProxies: [])
        #expect(none.resolve(peer: "203.0.113.9", forwardedFor: []) == "203.0.113.9")
        let proxy = ClientAddress(trustedProxies: ["10.0.0.0/8"])
        // A header from anyone else is ignored: the connection is the client.
        #expect(none.resolve(peer: "203.0.113.9", forwardedFor: ["198.51.100.1"]) == "203.0.113.9")
        #expect(proxy.resolve(peer: "203.0.113.9", forwardedFor: ["198.51.100.1"]) == "203.0.113.9")
        #expect(proxy.resolve(peer: "10.1.2.3", forwardedFor: ["198.51.100.1"]) == "198.51.100.1")
        #expect(proxy.resolve(peer: "10.1.2.3", forwardedFor: []) == "10.1.2.3")
        #expect(proxy.resolve(peer: nil, forwardedFor: ["198.51.100.1"]) == "unknown")
    }

    @Test func whatTheClientWroteOnTheLeftIsNotBelieved() {
        let proxy = ClientAddress(trustedProxies: ["10.0.0.1", "10.0.0.2"])
        // The client wrote 1.1.1.1; the proxy added the address it saw (the real client) at the end.
        #expect(proxy.resolve(peer: "10.0.0.1", forwardedFor: ["1.1.1.1, 198.51.100.7"]) == "198.51.100.7")
        #expect(proxy.resolve(peer: "10.0.0.1", forwardedFor: ["1.1.1.1", "198.51.100.7, 10.0.0.2"]) == "198.51.100.7")
        // An entry that is not an address leaves the proxy as the client (counted, never skipped).
        #expect(proxy.resolve(peer: "10.0.0.1", forwardedFor: ["198.51.100.7, garbage"]) == "10.0.0.1")
        #expect(proxy.resolve(peer: "10.0.0.1", forwardedFor: ["198.51.100.7, unknown"]) == "10.0.0.1")
        // Ports are cut off, as proxies write them.
        #expect(proxy.resolve(peer: "10.0.0.1", forwardedFor: ["198.51.100.7:51234"]) == "198.51.100.7")
        let v6 = ClientAddress(trustedProxies: []).resolve(peer: "2001:db8::5", forwardedFor: [])
        #expect(proxy.resolve(peer: "10.0.0.1", forwardedFor: ["[2001:db8::5]:443"]) == v6)
        #expect(proxy.resolve(peer: "10.0.0.1", forwardedFor: ["[2001:db8::5]"]) == v6)
        #expect(proxy.resolve(peer: "10.0.0.1", forwardedFor: ["1.2.3.4:port"]) == "10.0.0.1")
        #expect(proxy.resolve(peer: "10.0.0.1", forwardedFor: ["10.0.0.2"]) == "10.0.0.1")
    }

    @Test func v6ClientsAreCountedPerNetworkAndMappedAddressesAreV4() {
        let none = ClientAddress(trustedProxies: [])
        #expect(
            none.resolve(peer: "2001:db8:1:2::1", forwardedFor: [])
                == none.resolve(peer: "2001:db8:1:2:ffff::9", forwardedFor: []))
        #expect(
            none.resolve(peer: "2001:db8:1:2::1", forwardedFor: [])
                != none.resolve(peer: "2001:db8:1:3::1", forwardedFor: []))
        #expect(none.resolve(peer: "::ffff:203.0.113.9", forwardedFor: []) == "203.0.113.9")
        let proxy = ClientAddress(trustedProxies: ["fd00::/8", "::1"])
        #expect(
            proxy.resolve(peer: "::1", forwardedFor: ["2001:db8::5"])
                == none.resolve(peer: "2001:db8::5", forwardedFor: []))
    }

    @Test func networksAreChecked() {
        #expect(IPNetwork(parsing: "10.0.0.0/8") != nil)
        #expect(IPNetwork(parsing: "10.0.0.0/33") == nil)
        #expect(IPNetwork(parsing: "banana") == nil)
        #expect(IPNetwork(parsing: "::1/129") == nil)
        // The mapped form of a network is the IPv4 network; one wider than IPv4 is an error.
        let mapped = IPNetwork(parsing: "::ffff:10.0.0.0/104")
        #expect(mapped?.contains(IPNetwork.address("10.200.1.1") ?? []) == true)
        #expect(mapped?.contains(IPNetwork.address("11.0.0.1") ?? []) == false)
        #expect(IPNetwork(parsing: "::ffff:10.0.0.0/64") == nil)
        let network = IPNetwork(parsing: "192.168.4.0/22")
        #expect(network?.contains(IPNetwork.address("192.168.7.255") ?? []) == true)
        #expect(network?.contains(IPNetwork.address("192.168.8.0") ?? []) == false)
    }
}

struct RateLimitHTTPTests {
    @Test func aTokenOverItsLimitGets429AndOthersAreNotAffected() async throws {
        let env = try await Env(adjust: { $0.rateLimit.requestsPerMinute = 3 })
        try await env.run { client in
            for _ in 0..<3 { try #expect(await mcpCall(client, secret: readSecret).status == .ok) }
            let limited = try await mcpCall(client, secret: readSecret)
            #expect(limited.status == .tooManyRequests)
            #expect((Int(limited.headers[.retryAfter] ?? "") ?? 0) >= 1)
            #expect(!body(limited).contains(readSecret))
            try #expect(await mcpCall(client, secret: writeSecret).status == .ok)
            // The health check and an unknown path never use a token.
            try #expect(await httpGet(client, "/healthz").status == .ok)
        }
    }

    @Test func syncAndAgentsHaveLimitsOfTheirOwn() async throws {
        let env = try await Env(adjust: {
            $0.rateLimit.requestsPerMinute = 2
            $0.rateLimit.davRequestsPerMinute = 4
        })
        try await env.run { client in
            for _ in 0..<4 {
                let status = try await client.execute(
                    uri: "/dav/", method: propfind, headers: headers(readSecret, [(.depth, "1")])
                ) {
                    $0.status
                }
                #expect(status.code == 207)
            }
            let limited = try await client.execute(
                uri: "/dav/", method: propfind, headers: headers(readSecret, [(.depth, "1")])
            ) { $0 }
            #expect(limited.status == .tooManyRequests)
            try #expect(await mcpCall(client, secret: readSecret).status == .ok)
        }
    }

    @Test func aLimitOfZeroTurnsItOff() async throws {
        let env = try await Env(adjust: { $0.rateLimit.requestsPerMinute = 0 })
        try await env.run { client in
            for _ in 0..<30 { try #expect(await mcpCall(client, secret: readSecret).status == .ok) }
        }
    }

    @Test func aLockedClientIsRefusedWithAWrongSecretButAValidOneGoesThrough() async throws {
        let box = OpsLog()
        let env = try await Env(
            adjust: { $0.rateLimit.failedLogins = 3 }, log: { box.add($0) }, hooks: testPeer)
        try await env.run { client in
            for _ in 0..<3 {
                try #expect(
                    await mcpCall(client, secret: "wrong-wrong-wrong-wrong-0", from: "203.0.113.9").status
                        == .unauthorized)
            }
            // Nothing more can be tried: a wrong secret is 429 now, and it is not counted again ...
            let locked = try await mcpCall(client, secret: "wrong-wrong-wrong-wrong-1", from: "203.0.113.9")
            #expect(locked.status == .tooManyRequests)
            #expect(locked.headers[.retryAfter] != nil)
            // A request without any secret is not judged: it is asked for one (401 with the challenge).
            let anonymous = try await mcpCall(client, secret: nil, from: "203.0.113.9")
            #expect(anonymous.status == .unauthorized)
            #expect(anonymous.headers[.wwwAuthenticate] != nil)
            // ... but a valid one is let through, so whoever shares the address with the attacker is not shut out.
            try #expect(await mcpCall(client, secret: readSecret, from: "203.0.113.9").status == .ok)
            let dav = try await client.execute(
                uri: "/dav/", method: propfind,
                headers: headers(readSecret, [(.depth, "1"), (peerHeader, "203.0.113.9")])
            ) { $0.status }
            #expect(dav.code == 207)
            let badDAV = try await client.execute(
                uri: "/dav/", method: propfind,
                headers: headers("wrong-wrong-wrong-wrong-0", [(peerHeader, "203.0.113.9")])
            ) { $0.status }
            #expect(badDAV == .tooManyRequests)
            // Another client is fine, and so is the health check of the locked one.
            try #expect(
                await mcpCall(client, secret: "wrong-wrong-wrong-wrong-0", from: "203.0.113.10").status == .unauthorized
            )
            try #expect(await httpGet(client, "/healthz", [(peerHeader, "203.0.113.9")]).status == .ok)
        }
        #expect(lines(box).contains("too many wrong secrets"))
        #expect(!lines(box).contains("203.0.113"))
        #expect(!lines(box).contains("wrong-wrong"))
    }

    @Test func aValidTokenOfAnotherScopeOrVaultDoesNotPassALockout() async throws {
        let agent = "agent-secret-0123456789abcdefg"
        let env = try await Env(
            adjust: {
                $0.rateLimit.failedLogins = 3
                $0.tokens.append(AccessToken(name: "agent", secret: agent, permission: .write, scopes: [.mcp]))
            }, hooks: testPeer)
        try await env.run { client in
            for _ in 0..<3 {
                try #expect(
                    await mcpCall(client, secret: "wrong-wrong-wrong-wrong-0", from: "203.0.113.9").status
                        == .unauthorized)
            }
            // The token is valid, but not for WebDAV, and not for the vault `nothing`.
            let dav = try await client.execute(
                uri: "/dav/", method: propfind, headers: headers(agent, [(.depth, "1"), (peerHeader, "203.0.113.9")])
            ) { $0.status }
            #expect(dav == .tooManyRequests)
            let other = try await client.execute(
                uri: "/v/nothing/dav/", method: propfind,
                headers: headers(readSecret, [(.depth, "1"), (peerHeader, "203.0.113.9")])
            ) { $0.status }
            #expect(other == .tooManyRequests)
            try #expect(await mcpCall(client, secret: agent, from: "203.0.113.9").status == .ok)
        }
    }

    @Test func requestsWithoutASecretAreNotFailures() async throws {
        let env = try await Env(adjust: { $0.rateLimit.failedLogins = 3 }, hooks: testPeer)
        try await env.run { client in
            // A WebDAV client sends its first request without a login, to be asked for one.
            for _ in 0..<10 {
                let status = try await client.execute(
                    uri: "/dav/", method: propfind, headers: [peerHeader: "203.0.113.9"]
                ) { $0.status }
                #expect(status == .unauthorized)
            }
            try #expect(await mcpCall(client, secret: readSecret, from: "203.0.113.9").status == .ok)
        }
    }

    @Test func aForwardedForHeaderFromAnUnlistedSenderDoesNotDodgeTheLockout() async throws {
        let box = OpsLog()
        let env = try await Env(adjust: { $0.rateLimit.failedLogins = 3 }, log: { box.add($0) }, hooks: testPeer)
        let wrong = "wrong-wrong-wrong-wrong-0"
        try await env.run { client in
            // A new address in the header each time changes nothing: the connection is the client.
            for number in 0..<3 {
                let response = try await mcpCall(
                    client, secret: wrong, from: "10.0.0.5", forwarded: "198.51.100.\(number)")
                #expect(response.status == .unauthorized)
            }
            try #expect(
                await mcpCall(client, secret: wrong, from: "10.0.0.5", forwarded: "198.51.100.77").status
                    == .tooManyRequests)
            try #expect(await mcpCall(client, secret: wrong, from: "10.0.0.5").status == .tooManyRequests)
            // Those who share the address are not shut out: a valid secret goes through.
            try #expect(
                await mcpCall(client, secret: readSecret, from: "10.0.0.5", forwarded: "198.51.100.77").status == .ok)
            try #expect(await mcpCall(client, secret: wrong, from: "10.0.0.6").status == .unauthorized)
        }
        #expect(box.all.filter { $0.contains("X-Forwarded-For from a sender") }.count == 1)
    }

    @Test func behindATrustedProxyEveryClientHasItsOwnCount() async throws {
        let box = OpsLog()
        let env = try await Env(
            adjust: {
                $0.rateLimit.failedLogins = 3
                $0.rateLimit.trustedProxies = ["10.0.0.0/8"]
            }, log: { box.add($0) }, hooks: testPeer)
        let wrong = "wrong-wrong-wrong-wrong-0"
        try await env.run { client in
            for _ in 0..<3 {
                try #expect(
                    await mcpCall(client, secret: wrong, from: "10.0.0.5", forwarded: "198.51.100.1").status
                        == .unauthorized)
            }
            try #expect(
                await mcpCall(client, secret: wrong, from: "10.0.0.5", forwarded: "198.51.100.1").status
                    == .tooManyRequests)
            // Another client of the same proxy has its own count.
            try #expect(
                await mcpCall(client, secret: wrong, from: "10.0.0.5", forwarded: "198.51.100.2").status
                    == .unauthorized)
            // Two proxies in a row: the client is the first address that is not a proxy, from the right.
            try #expect(
                await mcpCall(client, secret: wrong, from: "10.0.0.5", forwarded: "1.1.1.1, 198.51.100.1, 10.0.0.9")
                    .status == .tooManyRequests)
            // An entry that is no address leaves the proxy as the client: it is counted against the proxy.
            for _ in 0..<3 {
                try #expect(
                    await mcpCall(client, secret: wrong, from: "10.0.0.5", forwarded: "198.51.100.3, unknown").status
                        == .unauthorized)
            }
            try #expect(
                await mcpCall(client, secret: wrong, from: "10.0.0.5", forwarded: "198.51.100.3, unknown").status
                    == .tooManyRequests)
        }
    }

    @Test func aLockoutEndsAndLimitsOfZeroAreOff() async throws {
        let env = try await Env(adjust: { $0.rateLimit.failedLogins = 0 }, hooks: testPeer)
        try await env.run { client in
            for _ in 0..<30 {
                try #expect(
                    await mcpCall(client, secret: "wrong-wrong-wrong-wrong-0", from: "203.0.113.9").status
                        == .unauthorized)
            }
            try #expect(await mcpCall(client, secret: readSecret, from: "203.0.113.9").status == .ok)
        }
    }
}

// MARK: Calendar feeds

struct FeedAuthenticationTests {
    private func basicFeedEnv(
        box: OpsLog = OpsLog(), adjust: @escaping @Sendable (inout ServerConfiguration) -> Void = { _ in }
    ) async throws -> Env {
        try await Env(
            adjust: {
                var feed = CalendarFeed(name: "private-calendar", secret: SecretDigest.digest(of: basicFeedSecret))
                feed.basicAuth = true
                $0.feeds.append(feed)
                adjust(&$0)
            }, log: { box.add($0) }, hooks: testPeer)
    }

    @Test func aFeedReadWithBasicHasNoSecretInItsAddress() async throws {
        let env = try await basicFeedEnv()
        try await env.run { client in
            let uri = "/ical/private-calendar/tasks.ics"
            let asked = try await httpGet(client, uri)
            #expect(asked.status == .unauthorized)
            #expect(asked.headers[.wwwAuthenticate]?.hasPrefix("Basic") == true)
            let wrong = try await httpGet(client, uri, [basicHeader("wrong-wrong-wrong-wrong-0")])
            #expect(wrong.status == .unauthorized)
            // A token of the MCP endpoint is not the password of a calendar.
            try #expect(await httpGet(client, uri, [basicHeader(readSecret)]).status == .unauthorized)
            let good = try await httpGet(client, uri, [basicHeader(basicFeedSecret)])
            #expect(good.status == .ok)
            #expect(good.headers[.contentType]?.hasPrefix("text/calendar") == true)
            #expect(body(good).contains("BEGIN:VCALENDAR"))
            #expect(body(good).contains("Odevzdat zprávu"))
            #expect(!body(good).contains("Tajný úkol"))
            #expect(good.headers[.vary] == "Authorization")
            // Bearer works for clients that can send it; the variant with to-dos is there as well.
            try #expect(
                await httpGet(
                    client, "/ical/private-calendar/tasks-vtodo.ics", [(.authorization, "Bearer \(basicFeedSecret)")]
                ).status == .ok)
            // Conditional requests as before.
            let etag = try #require(good.headers[.eTag])
            try #expect(
                await httpGet(client, uri, [basicHeader(basicFeedSecret), (.ifNoneMatch, etag)]).status == .notModified)
        }
    }

    @Test func aClientThatMustBeAskedForAPasswordIsAskedFromALockedAddress() async throws {
        let env = try await basicFeedEnv(adjust: { $0.rateLimit.failedLogins = 3 })
        try await env.run { client in
            let uri = "/ical/private-calendar/tasks.ics"
            let peer = (peerHeader, "203.0.113.9")
            for _ in 0..<3 {
                try #expect(await httpGet(client, "/ical/wrong-wrong-wrong/tasks.ics", [peer]).status == .notFound)
            }
            // The address is locked: a secret in an address or a wrong password is 429 ...
            try #expect(await httpGet(client, "/ical/wrong-wrong-wrong/tasks.ics", [peer]).status == .tooManyRequests)
            try #expect(
                await httpGet(client, uri, [peer, basicHeader("wrong-wrong-wrong-wrong-0")]).status == .tooManyRequests)
            // ... but a calendar that has to ask for its password still can: no password, the challenge.
            let asked = try await httpGet(client, uri, [peer])
            #expect(asked.status == .unauthorized)
            #expect(asked.headers[.wwwAuthenticate]?.hasPrefix("Basic") == true)
            // And the password that is then typed is valid.
            try #expect(await httpGet(client, uri, [peer, basicHeader(basicFeedSecret)]).status == .ok)
        }
    }

    @Test func theSecretOfABasicFeedDoesNotWorkInTheAddress() async throws {
        let env = try await basicFeedEnv()
        try await env.run { client in
            try #expect(await httpGet(client, "/ical/\(basicFeedSecret)/tasks.ics").status == .notFound)
            try #expect(await httpGet(client, "/ical/\(feedSecret)/tasks.ics").status == .ok)
            // And a feed with the secret in the address does not answer to its name.
            try #expect(await httpGet(client, "/ical/Work/tasks.ics", [basicHeader(feedSecret)]).status == .notFound)
        }
    }

    @Test func wrongFeedSecretsCountAsFailedLoginsAndTheLogHasNoSecret() async throws {
        let box = OpsLog()
        let env = try await basicFeedEnv(box: box, adjust: { $0.rateLimit.failedLogins = 4 })
        try await env.run { client in
            for number in 0..<2 {
                try #expect(
                    await httpGet(
                        client, "/ical/guess-\(number)-0123456789abcdef/tasks.ics", [(peerHeader, "203.0.113.9")]
                    )
                    .status == .notFound)
            }
            for _ in 0..<2 {
                try #expect(
                    await httpGet(
                        client, "/ical/private-calendar/tasks.ics",
                        [basicHeader("wrong-wrong-wrong-wrong-0"), (peerHeader, "203.0.113.9")]
                    ).status == .unauthorized)
            }
            // Locked out: a wrong secret is 429, the right one goes through.
            try #expect(
                await httpGet(client, "/ical/guess-9-0123456789abcdef/tasks.ics", [(peerHeader, "203.0.113.9")]).status
                    == .tooManyRequests)
            try #expect(
                await httpGet(
                    client, "/ical/private-calendar/tasks.ics",
                    [basicHeader(basicFeedSecret), (peerHeader, "203.0.113.9")]
                )
                .status == .ok)
            try #expect(
                await httpGet(client, "/ical/\(feedSecret)/tasks.ics", [(peerHeader, "203.0.113.9")]).status == .ok)
            try #expect(
                await httpGet(client, "/ical/\(feedSecret)/tasks.ics", [(peerHeader, "203.0.113.10")]).status == .ok)
        }
        for line in box.all {
            #expect(!line.contains(feedSecret) && !line.contains(basicFeedSecret) && !line.contains("guess-"))
        }
    }

    @Test func aFeedHasItsOwnLimit() async throws {
        let env = try await basicFeedEnv(adjust: { $0.rateLimit.feedRequestsPerMinute = 2 })
        try await env.run { client in
            try #expect(await httpGet(client, "/ical/\(feedSecret)/tasks.ics").status == .ok)
            try #expect(await httpGet(client, "/ical/\(feedSecret)/tasks.ics").status == .ok)
            try #expect(await httpGet(client, "/ical/\(feedSecret)/tasks.ics").status == .tooManyRequests)
            try #expect(
                await httpGet(client, "/ical/private-calendar/tasks.ics", [basicHeader(basicFeedSecret)]).status == .ok)
        }
    }

    @Test func theConfigurationChecksTheNameOfABasicFeed() throws {
        func parse(_ name: String) throws -> ServerConfiguration {
            try ServerConfiguration.parse(
                fileText: """
                    [vault]
                    path = "/v"
                    [[ical.feeds]]
                    name = "\(name)"
                    token = "\(basicFeedSecret)"
                    basic_auth = true
                    """)
        }
        try #expect(parse("work-2").feeds[0].basicAuth)
        #expect(throws: ConfigurationError.self) { try parse("a b") }
        #expect(throws: ConfigurationError.self) { try parse("a/b") }
        #expect(throws: ConfigurationError.self) { try parse("Úkoly") }
    }

    @Test func thePathOfAFeedIsRedactedWhereItGoesIntoALog() async throws {
        let env = try await Env()
        func redacted(_ path: String, prefix: [String] = [], _ kind: EndpointKind = .ical) -> String {
            let route = env.server.route(path: path, prefix: ([], prefix))
            return LogPath.redacted(path, route: route, kind: kind)
        }
        #expect(redacted("/ical/\(feedSecret)/tasks.ics") == "/ical/<redacted>/tasks.ics")
        #expect(redacted("/ical/\(feedSecret)/tasks-vtodo.ics") == "/ical/<redacted>/tasks-vtodo.ics")
        // The word "ical" in the public prefix, or spelled with a percent escape, does not fool it.
        #expect(redacted("/ical/ical/\(feedSecret)/tasks.ics", prefix: ["ical"]) == "/ical/ical/<redacted>/tasks.ics")
        #expect(redacted("/%69cal/\(feedSecret)/tasks.ics") == "/%69cal/<redacted>/tasks.ics")
        #expect(
            redacted("/notes/ical/\(feedSecret)/tasks.ics", prefix: ["notes"]) == "/notes/ical/<redacted>/tasks.ics")
        #expect(redacted("/dav/Plán.md", .dav) == "/dav/Plán.md")
        #expect(!redacted("/v/default/ical/\(feedSecret)/tasks.ics").contains(feedSecret))
    }
}
