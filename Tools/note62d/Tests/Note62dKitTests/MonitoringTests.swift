import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import MCPKit
import Testing
import VaultKit

@testable import Note62dKit

// The metrics, the protection of /healthz and the limit of file watches (docs/13).

// MARK: Metrics and health

struct MetricsTests {
    private func authorized(_ secret: String = monitoringSecret) -> (HTTPField.Name, String) {
        (.authorization, "Bearer \(secret)")
    }

    private func enabled(_ configuration: inout ServerConfiguration) {
        configuration.monitoring.metrics = true
        configuration.monitoring.token = SecretDigest.digest(of: monitoringSecret)
    }

    @Test func metricsAreOffByDefault() async throws {
        let env = try await Env()
        try await env.run { client in
            try #expect(await httpGet(client, "/metrics").status == .notFound)
            try #expect(await httpGet(client, "/metrics", [authorized()]).status == .notFound)
        }
    }

    @Test func onlyTheMonitoringTokenOpensThem() async throws {
        let env = try await Env(adjust: { self.enabled(&$0) })
        try await env.run { client in
            try #expect(await httpGet(client, "/metrics").status == .unauthorized)
            try #expect(
                await httpGet(client, "/metrics", [authorized("wrong-wrong-wrong-wrong-0")]).status == .unauthorized)
            // The tokens of the MCP endpoint, of the sync and of the feeds are not the monitoring token ...
            for secret in [readSecret, writeSecret, feedSecret] {
                try #expect(await httpGet(client, "/metrics", [authorized(secret)]).status == .unauthorized)
            }
            try #expect(await httpGet(client, "/metrics", [basicHeader(monitoringSecret)]).status == .unauthorized)
            let good = try await httpGet(client, "/metrics", [authorized()])
            #expect(good.status == .ok)
            #expect(good.headers[.contentType]?.hasPrefix("text/plain") == true)
            // ... and the other way round.
            try #expect(await mcpCall(client, secret: monitoringSecret).status == .unauthorized)
            let dav = try await client.execute(uri: "/dav/", method: propfind, headers: headers(monitoringSecret)) {
                $0.status
            }
            #expect(dav == .unauthorized)
            try #expect(await httpGet(client, "/ical/\(monitoringSecret)/tasks.ics").status == .notFound)
            let post = try await client.execute(
                uri: "/metrics", method: .post, headers: [authorized().0: authorized().1]
            ) { $0.status }
            #expect(post == .methodNotAllowed)
            // It is not served under a vault.
            try #expect(await httpGet(client, "/v/default/metrics", [authorized()]).status == .notFound)
        }
    }

    @Test func theTextHasCountsAndTimesAndNothingFromTheNotes() async throws {
        let box = OpsLog()
        let env = try await Env(adjust: { self.enabled(&$0) }, log: { box.add($0) }, hooks: testPeer)
        try await env.run { client in
            _ = try await mcpCall(client, secret: readSecret)
            _ = try await mcpCall(client, secret: "wrong-wrong-wrong-wrong-0")
            _ = try await httpGet(client, "/ical/\(feedSecret)/tasks.ics")
            _ = try await httpGet(client, "/ical/unknown-unknown-unknown-1/tasks.ics")
            _ = try await httpGet(client, "/dav/Plán.md", [basicHeader(readSecret)])
            _ = try await httpGet(client, "/v/Tajné/anything")
            let text = body(try await httpGet(client, "/metrics", [authorized()]))
            #expect(text.contains("# TYPE note62d_http_requests_total counter"))
            #expect(text.contains("note62d_http_requests_total{code=\"200\",endpoint=\"mcp\"} 1"))
            #expect(text.contains("note62d_http_requests_total{code=\"401\",endpoint=\"mcp\"} 1"))
            #expect(text.contains("note62d_http_requests_total{code=\"200\",endpoint=\"ical\"} 1"))
            #expect(text.contains("note62d_http_requests_total{code=\"404\",endpoint=\"ical\"} 1"))
            #expect(text.contains("note62d_http_requests_total{code=\"404\",endpoint=\"other\"} 1"))
            #expect(text.contains("note62d_auth_failures_total{endpoint=\"mcp\"} 1"))
            #expect(text.contains("note62d_auth_failures_total{endpoint=\"ical\"} 1"))
            #expect(text.contains("note62d_vault_ready{vault=\"default\"} 1"))
            #expect(text.contains("note62d_notes{vault=\"default\"} "))
            #expect(text.contains("note62d_tasks{vault=\"default\"} "))
            #expect(text.contains("note62d_index_runs_total{vault=\"default\"} 1"))
            #expect(text.contains("note62d_index_errors_total{vault=\"default\"} 0"))
            #expect(text.contains("note62d_index_last_duration_seconds{vault=\"default\"} "))
            #expect(text.contains("note62d_info{version=\"\(NoteServer.version)\"} 1"))
            // Whatever the notes, the paths and the clients said or sent is not in it.
            for forbidden in [
                "Plán", "Ostatní", "Tajn", "Odevzdat", "Private", ".md", "Žlutoučký", "guess", "unknown-unknown",
                readSecret, writeSecret, feedSecret, monitoringSecret, SecretDigest.digest(of: monitoringSecret),
                "sha256", "reader", "writer", env.root.path, env.base.path, "203.0.113",
            ] {
                #expect(!text.contains(forbidden), "'\(forbidden)' is in the metrics")
            }
        }
        for line in box.all { #expect(!line.contains(monitoringSecret)) }
    }

    @Test func labelsStayFewWhateverIsAskedFor() async throws {
        let env = try await Env(adjust: { self.enabled(&$0) })
        try await env.run { client in
            for number in 0..<40 { _ = try await httpGet(client, "/nothing-\(number)/x\(number)") }
            let text = body(try await httpGet(client, "/metrics", [authorized()]))
            #expect(text.contains("note62d_http_requests_total{code=\"404\",endpoint=\"other\"} 40"))
            #expect(!text.contains("nothing-"))
        }
    }

    @Test func aFailedVaultIsToldWithoutTheReason() async throws {
        let env = try await Env(ready: false, adjust: { self.enabled(&$0) })
        try await env.run { client in
            let text = body(try await httpGet(client, "/metrics", [authorized()]))
            #expect(text.contains("note62d_vault_ready{vault=\"default\"} 0"))
            #expect(text.contains("note62d_vault_failed{vault=\"default\"} 0"))
        }
    }

    @Test func everyVaultIsListedAndTheMonitoringTokenOpensNoVault() async throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("note62d-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        for name in ["one", "two"] {
            try Env.write(base.appendingPathComponent(name), "Poznámka \(name).md", "# \(name)\n")
            _ = try Vault.open(at: base.appendingPathComponent(name))
        }
        var configuration = ServerConfiguration(
            vaults: ["one", "two"].map {
                VaultConfiguration(
                    name: $0, path: base.appendingPathComponent($0).path,
                    indexDirectory: base.appendingPathComponent("i-\($0)").path)
            })
        configuration.tokens = [AccessToken(name: "t", secret: readSecret, permission: .read, vaults: ["one"])]
        enabled(&configuration)
        let server = try NoteServer(configuration: configuration, log: { _ in })
        try await server.synchronize()
        try await server.makeApplication().test(.router) { client in
            let text = body(try await httpGet(client, "/metrics", [authorized()]))
            #expect(text.contains("note62d_vault_ready{vault=\"one\"} 1"))
            #expect(text.contains("note62d_vault_ready{vault=\"two\"} 1"))
            #expect(!text.contains("Poznámka"))
            // The token of one vault is a wrong secret for the other vault, and the monitoring token for both.
            try #expect(await mcpCall(client, secret: readSecret, uri: "/v/one/mcp").status == .ok)
            try #expect(await mcpCall(client, secret: readSecret, uri: "/v/two/mcp").status == .unauthorized)
            try #expect(await mcpCall(client, secret: monitoringSecret, uri: "/v/one/mcp").status == .unauthorized)
            try #expect(await httpGet(client, "/metrics", [authorized(readSecret)]).status == .unauthorized)
        }
    }

    @Test func metricsHaveALimitOfTheirOwn() async throws {
        let env = try await Env(adjust: {
            self.enabled(&$0)
            $0.rateLimit.requestsPerMinute = 2
        })
        try await env.run { client in
            try #expect(await httpGet(client, "/metrics", [authorized()]).status == .ok)
            try #expect(await httpGet(client, "/metrics", [authorized()]).status == .ok)
            try #expect(await httpGet(client, "/metrics", [authorized()]).status == .tooManyRequests)
            try #expect(await mcpCall(client, secret: readSecret).status == .ok)
        }
    }

    @Test func healthzCanRequireTheMonitoringToken() async throws {
        let env = try await Env(adjust: {
            self.enabled(&$0)
            $0.monitoring.healthzPublic = false
        })
        try await env.run { client in
            try #expect(await httpGet(client, "/healthz").status == .unauthorized)
            try #expect(
                await httpGet(client, "/healthz", [(.authorization, "Bearer \(readSecret)")]).status == .unauthorized)
            try #expect(await httpGet(client, "/healthz", [authorized()]).status == .ok)
        }
        // Public by default, as the health check of the container needs.
        let open = try await Env()
        try await open.run { client in
            try #expect(await httpGet(client, "/healthz").status == .ok)
        }
    }
}

// MARK: Watch limit

struct WatchLimitTests {
    @Test func aVaultThatWouldTakeMostOfTheWatchesIsPolled() {
        #expect(WatchLimit.decide(folders: 10, limit: nil) == .events)
        #expect(WatchLimit.decide(folders: 10, limit: 8192) == .events)
        #expect(WatchLimit.decide(folders: 4096, limit: 8192) == .events)
        #expect(WatchLimit.decide(folders: 4097, limit: 8192) == .polling(folders: 4097, limit: 8192))
        #expect(WatchLimit.decide(folders: 1, limit: 0) == .events)
    }

    @Test func foldersAreCountedWithoutFollowingLinksAndStopAtTheCap() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("note62d-folders-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["a/b/c", "a/d", "e"] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try Data().write(to: root.appendingPathComponent("a/file.md"))
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("link"), withDestinationURL: root.appendingPathComponent("a"))
        #expect(WatchLimit.countFolders(under: root, cap: 1000) == 5)
        #expect(WatchLimit.countFolders(under: root, cap: 3) == 3)
        let counted = WatchLimit.countFolders(under: root, cap: 1000)
        #expect(WatchLimit.decide(folders: counted, limit: 10) == .events)
        #expect(WatchLimit.decide(folders: counted, limit: 9) == .polling(folders: 5, limit: 9))
    }

    @Test func aVaultOverTheLimitIsPolledAndSaysSo() async throws {
        let box = OpsLog()
        // The test vault has the folders Private and .note62: more than half of a limit of 3.
        let env = try await Env(
            ready: false,
            adjust: {
                $0.monitoring.metrics = true; $0.monitoring.token = monitoringSecret
            },
            log: { box.add($0) }, hooks: NoteServer.Hooks(registryInterval: 0, inotifyLimit: 3))
        let running = Task { await env.server.indexAndWatch() }
        defer { running.cancel() }
        try await env.run { client in
            var text = ""
            for _ in 0..<100 {
                text = body(try await httpGet(client, "/metrics", [(.authorization, "Bearer \(monitoringSecret)")]))
                if text.contains("note62d_vault_ready{vault=\"default\"} 1") { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(text.contains("note62d_vault_ready{vault=\"default\"} 1"))
            #expect(text.contains("note62d_watcher{mode=\"polling\",vault=\"default\"} 1"))
        }
        #expect(lines(box).contains("fs.inotify.max_user_watches"))
    }

    @Test func theWatchesAreCountedOverAllVaultsTogether() async throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("note62d-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        for name in ["one", "two"] {
            try Env.write(base.appendingPathComponent(name), "Sub/\(name).md", "# \(name)\n")
            _ = try Vault.open(at: base.appendingPathComponent(name))
        }
        func configuration() -> ServerConfiguration {
            var configuration = ServerConfiguration(
                vaults: ["one", "two"].map {
                    VaultConfiguration(
                        name: $0, path: base.appendingPathComponent($0).path,
                        indexDirectory: base.appendingPathComponent("i-\($0)").path)
                })
            configuration.monitoring.metrics = true
            configuration.monitoring.token = monitoringSecret
            return configuration
        }
        // Each vault has two folders (Sub and .note62): alone half of 7 is enough, together four are not.
        func mode(limit: Int) async throws -> String {
            let server = try NoteServer(
                configuration: configuration(), extraTools: [], log: { _ in },
                hooks: NoteServer.Hooks(registryInterval: 0, inotifyLimit: limit))
            let running = Task { await server.indexAndWatch() }
            defer { running.cancel() }
            return try await server.makeApplication().test(.router) { client -> String in
                var text = ""
                for _ in 0..<100 {
                    text = body(try await httpGet(client, "/metrics", [(.authorization, "Bearer \(monitoringSecret)")]))
                    let ready = ["one", "two"].allSatisfy { text.contains("note62d_vault_ready{vault=\"\($0)\"} 1") }
                    if ready { break }
                    try await Task.sleep(for: .milliseconds(100))
                }
                return text
            }
        }
        let together = try await mode(limit: 7)
        #expect(together.contains("note62d_watcher{mode=\"polling\",vault=\"one\"} 1"))
        #expect(together.contains("note62d_watcher{mode=\"polling\",vault=\"two\"} 1"))
        let roomy = try await mode(limit: 9)
        #expect(!roomy.contains("mode=\"polling\""))
    }

    @Test func aRefusedBodyIsCountedInTheRequests() async throws {
        let env = try await Env(adjust: {
            $0.monitoring.metrics = true
            $0.monitoring.token = monitoringSecret
        })
        try await env.run { client in
            var headers = opsMCPHeaders
            headers[.authorization] = "Bearer \(readSecret)"
            let big = ByteBuffer(bytes: [UInt8](repeating: 0x20, count: NoteServer.maxBodyBytes + 10))
            let response = try await client.execute(uri: "/mcp", method: .post, headers: headers, body: big) { $0 }
            #expect(response.status == .contentTooLarge)
            let text = body(try await httpGet(client, "/metrics", [(.authorization, "Bearer \(monitoringSecret)")]))
            #expect(text.contains("note62d_http_requests_total{code=\"413\",endpoint=\"mcp\"} 1"))
        }
    }
}
