import Foundation
import Testing

@testable import SyncKit

private let integrationServerIsConfigured = IntegrationServer.configured != nil

/// Tests against a real WebDAV server, run in CI against rclone and Apache `mod_dav` (see `.github/workflows`).
/// Skipped unless `SYNCKIT_WEBDAV_URL` is set (optionally `SYNCKIT_WEBDAV_USER` and `SYNCKIT_WEBDAV_PASSWORD`).
/// Every test works in its own folder on the server and removes it afterwards.
@Suite(.enabled(if: integrationServerIsConfigured, "SYNCKIT_WEBDAV_URL is not set"))
struct WebDAVIntegrationTests {
    private func withEndpoint(_ body: (WebDAVEndpoint) async throws -> Void) async throws {
        let server = try #require(IntegrationServer.configured)
        let (endpoint, cleanup) = try await server.freshEndpoint()
        do {
            try await body(endpoint)
        } catch {
            await cleanup()
            throw error
        }
        await cleanup()
    }

    @Test func probeReportsWhatTheServerCan() async throws {
        try await withEndpoint { endpoint in
            let profile = endpoint.profile
            print("WebDAV profile: \(profile)")
            #expect(profile.protection != .no || !profile.usableETags)
            #expect(endpoint.adapter().capabilities.contains(.serverSideMove))
        }
    }

    @Test func adapterContract() async throws {
        try await withEndpoint { endpoint in
            try await runAdapterContract(endpoint.adapter())
        }
    }

    @Test func twoDevicesSynchronizeAndResolveAConflict() async throws {
        try await withEndpoint { endpoint in
            let clock = TestClock()
            let mac = TestDevice("Mac", clock: clock, adapter: endpoint.adapter(), hooks: AdapterHooks())
            let phone = TestDevice("Phone", clock: clock, adapter: endpoint.adapter(), hooks: AdapterHooks())
            await mac.edit("Notes/a.md", "1\n2\n3\n4\n5\n")
            await mac.edit("pic.bin", "binary")
            try await mac.sync()
            try await phone.sync()
            #expect(await phone.local.text("Notes/a.md") == "1\n2\n3\n4\n5\n")

            // Non-overlapping changes merge. (Files written a moment ago are not written over: the pauses let the
            // server's clock move on, see `IntegrationServer.pause`.)
            await IntegrationServer.pause()
            await mac.edit("Notes/a.md", "ONE\n2\n3\n4\n5\n")
            await phone.edit("Notes/a.md", "1\n2\n3\n4\nFIVE\n")
            try await mac.sync(advance: 3)
            await IntegrationServer.pause()
            let merged = try await phone.sync(advance: 3)
            #expect(merged.merged == ["Notes/a.md"])
            await IntegrationServer.pause()
            try await mac.sync(advance: 3)
            try await phone.sync(advance: 3)
            let expected = "ONE\n2\n3\n4\nFIVE\n"
            #expect(await mac.local.text("Notes/a.md") == expected)
            #expect(await phone.local.text("Notes/a.md") == expected)

            // A rename travels as a move, a deletion as a deletion.
            await IntegrationServer.pause()
            let content = try #require(await mac.local.text("pic.bin"))
            await mac.local.remove("pic.bin")
            await mac.edit("Files/pic.bin", content)
            let moved = try await mac.sync(advance: 3)
            #expect(moved.moved == [.init(from: "pic.bin", to: "Files/pic.bin", wasUploaded: true)])
            try await phone.sync(advance: 3)
            #expect(await phone.local.text("Files/pic.bin") == "binary")
            #expect(await phone.local.text("pic.bin") == nil)
        }
    }

    @Test func fuzzAgainstTheRealServer() async throws {
        let environment = ProcessInfo.processInfo.environment
        let seeds = Int(environment["SYNCKIT_WEBDAV_FUZZ_SEEDS"] ?? "") ?? 4
        let steps = Int(environment["SYNCKIT_WEBDAV_FUZZ_STEPS"] ?? "") ?? 40
        let first = UInt64(environment["SYNCKIT_FUZZ_SEED"] ?? "") ?? 1
        for offset in 0..<seeds {
            let seed = first + UInt64(offset)
            try await withEndpoint { endpoint in
                let backend = WebDAVFuzzBackend(endpoint: endpoint)
                let scenario = FuzzScenario(seed: seed, steps: steps, backend: backend)
                scenario.pauseBeforeQuietRound = { await IntegrationServer.pause() }
                let violations = await scenario.run()
                if !violations.isEmpty {
                    let trace = scenario.ledger.trace.suffix(80).joined(separator: "\n")
                    Issue.record(
                        Comment(
                            rawValue:
                                "webdav fuzz seed \(seed) (protection \(endpoint.profile.protection)): "
                                + violations.joined(separator: "\n") + "\n" + trace))
                }
            }
        }
    }
}
