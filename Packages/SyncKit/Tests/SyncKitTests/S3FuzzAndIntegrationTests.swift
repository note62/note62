import Foundation
import Testing

@testable import SyncKit

/// The fuzz scenario of `FuzzTests` (2 or 3 devices, random edits, renames, deletions, other clients, lost answers)
/// over the S3 adapter and the in-process S3 service; failures are repeated with `SYNCKIT_FUZZ_SEED=<seed>
/// SYNCKIT_FUZZ_SEEDS=1`.
@Suite struct S3FuzzTests {
    private static var environment: [String: String] { ProcessInfo.processInfo.environment }

    @Test func fuzzConvergenceAndNoLossOverS3() async throws {
        let seeds = Int(Self.environment["SYNCKIT_FUZZ_SEEDS"] ?? "") ?? 20
        let steps = Int(Self.environment["SYNCKIT_FUZZ_STEPS"] ?? "") ?? 60
        let first = UInt64(Self.environment["SYNCKIT_FUZZ_SEED"] ?? "") ?? 1
        var failures = 0
        for offset in 0..<seeds {
            let seed = first + UInt64(offset)
            // Every third seed runs against a service without conditional writes (the limited mode).
            let quirks = FakeS3Server.Quirks(honorsPutConditions: seed % 3 != 0)
            let fake = FakeS3Server(configuration: FakeS3Server.configuration(), quirks: quirks)
            let endpoint = try await S3Endpoint.fake(fake)
            let scenario = FuzzScenario(seed: seed, steps: steps, backend: S3FuzzBackend(endpoint: endpoint))
            let violations = await scenario.run()
            if !violations.isEmpty {
                failures += 1
                let trace = scenario.ledger.trace.suffix(80).joined(separator: "\n")
                Issue.record(
                    Comment(
                        rawValue: "s3 fuzz seed \(seed) (protection \(endpoint.profile.protection)): "
                            + violations.joined(separator: "\n") + "\n" + trace))
                if failures >= 3 { break }
            }
        }
    }
}

private let s3ServerIsConfigured = S3IntegrationServer.configured != nil

/// Tests against a real S3 service, run in CI against Garage (see `.github/workflows/ci.yml`). Skipped unless
/// `SYNCKIT_S3_ENDPOINT` and `SYNCKIT_S3_BUCKET` are set (see ``S3IntegrationServer``). Every test works under
/// its own prefix and removes its objects afterwards.
@Suite(.enabled(if: s3ServerIsConfigured, "SYNCKIT_S3_ENDPOINT is not set"))
struct S3IntegrationTests {
    private func withEndpoint(_ body: (S3Endpoint) async throws -> Void) async throws {
        let server = try #require(S3IntegrationServer.configured)
        let (endpoint, cleanup) = try await server.freshEndpoint()
        do {
            try await body(endpoint)
        } catch {
            await cleanup()
            throw error
        }
        await cleanup()
    }

    @Test func probeReportsWhatTheServiceCan() async throws {
        try await withEndpoint { endpoint in
            print("S3 profile: \(endpoint.profile)")
            #expect(endpoint.profile.usableETags)
            #expect(endpoint.adapter().capabilities.contains(.serverSideMove))
        }
    }

    @Test func adapterContract() async throws {
        try await withEndpoint { endpoint in
            try await runAdapterContract(endpoint.adapter())
        }
    }

    @Test func contentHashMetadataRoundTrip() async throws {
        try await withEndpoint { endpoint in
            let adapter = endpoint.adapter()
            let data = Data("hash me".utf8)
            let hash = ContentHash.sha256Hex(data)
            _ = try await adapter.write("h.md", data: data, condition: .createOnly)
            let stat = try await adapter.stat("h.md")
            print("S3 metadata x-amz-meta-sha256 kept: \(stat?.contentHash == hash)")
            // Kept, or not kept by the service; never a wrong value.
            #expect(stat?.contentHash == nil || stat?.contentHash == hash)
            #expect(try await adapter.read("h.md").info.contentHash == stat?.contentHash)
        }
    }

    @Test func listingOfMoreThanOnePage() async throws {
        try await withEndpoint { endpoint in
            let names = (0..<7).map { "Bulk/n\($0).md" } + ["a b+c&d.md", "Složka/ž.md"]
            let writer = endpoint.adapter()
            for name in names { _ = try await writer.write(name, data: Data(name.utf8), condition: .createOnly) }
            // Three keys per page: three pages, the continuation token travels through the signature.
            let listing = try await endpoint.adapter(pageSize: 3).list(since: nil)
            #expect(listing.entries.map(\.path) == names.sorted())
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

            await mac.edit("Notes/a.md", "ONE\n2\n3\n4\n5\n")
            await phone.edit("Notes/a.md", "1\n2\n3\n4\nFIVE\n")
            try await mac.sync(advance: 3)
            let merged = try await phone.sync(advance: 3)
            #expect(merged.merged == ["Notes/a.md"])
            try await mac.sync(advance: 3)
            try await phone.sync(advance: 3)
            let expected = "ONE\n2\n3\n4\nFIVE\n"
            #expect(await mac.local.text("Notes/a.md") == expected)
            #expect(await phone.local.text("Notes/a.md") == expected)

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

    @Test func fuzzWithTwoAndThreeDevicesAgainstTheRealService() async throws {
        let environment = ProcessInfo.processInfo.environment
        let seeds = Int(environment["SYNCKIT_S3_FUZZ_SEEDS"] ?? "") ?? 4
        let steps = Int(environment["SYNCKIT_S3_FUZZ_STEPS"] ?? "") ?? 40
        let first = UInt64(environment["SYNCKIT_FUZZ_SEED"] ?? "") ?? 1
        for offset in 0..<seeds {
            let seed = first + UInt64(offset)
            try await withEndpoint { endpoint in
                let scenario = FuzzScenario(seed: seed, steps: steps, backend: S3FuzzBackend(endpoint: endpoint))
                let violations = await scenario.run()
                if !violations.isEmpty {
                    let trace = scenario.ledger.trace.suffix(80).joined(separator: "\n")
                    Issue.record(
                        Comment(
                            rawValue: "s3 fuzz seed \(seed) (protection \(endpoint.profile.protection)): "
                                + violations.joined(separator: "\n") + "\n" + trace))
                }
            }
        }
    }
}
