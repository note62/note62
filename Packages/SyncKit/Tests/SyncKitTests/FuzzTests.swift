import Foundation
import Testing

@testable import SyncKit

/// Property test: 2 or 3 simulated devices and an in-memory server, random user edits, renames, deletions,
/// edits by a client that is not under test, conflicts, lost answers and failed requests, in a random order.
///
/// Invariants after the network is quiet:
/// 1. Convergence: every device and the server hold the same files, and one more run changes nothing.
/// 2. No loss: every line or file content a user wrote and did not remove is in the result, in the history, in a
///    device's trash (a conflict copy is an ordinary file of the result).
///
/// Everything is derived from the seed, so a failure is reproduced with `SYNCKIT_FUZZ_SEED=<seed>
/// SYNCKIT_FUZZ_SEEDS=1`. A longer run: `SYNCKIT_FUZZ_SEEDS=3000 SYNCKIT_FUZZ_STEPS=150 swift test --filter fuzz`.
@Suite struct FuzzTests {
    private static var environment: [String: String] { ProcessInfo.processInfo.environment }
    private static var seedCount: Int { Int(environment["SYNCKIT_FUZZ_SEEDS"] ?? "") ?? 60 }
    private static var firstSeed: UInt64 { UInt64(environment["SYNCKIT_FUZZ_SEED"] ?? "") ?? 1 }
    private static var stepCount: Int { Int(environment["SYNCKIT_FUZZ_STEPS"] ?? "") ?? 70 }

    @Test func fuzzConvergenceAndNoLoss() async throws {
        var failures = 0
        for offset in 0..<Self.seedCount {
            let seed = Self.firstSeed + UInt64(offset)
            let scenario = FuzzScenario(seed: seed, steps: Self.stepCount)
            let violations = await scenario.run()
            if !violations.isEmpty {
                failures += 1
                let trace = scenario.ledger.trace.suffix(80).joined(separator: "\n")
                let header = "fuzz seed \(seed) failed (repeat: SYNCKIT_FUZZ_SEED=\(seed) SYNCKIT_FUZZ_SEEDS=1):"
                let list = violations.joined(separator: "\n")
                Issue.record(Comment(rawValue: "\(header)\n\(list)\n--- trace (last 80) ---\n\(trace)"))
                if failures >= 3 { break }
            }
        }
    }
}

/// The server side of a fuzz scenario: where devices connect and how "another client" changes files.
protocol FuzzBackend: Sendable {
    /// True when every connection honors conditional writes (then writes in the middle of a run are safe).
    var allowsInterleaving: Bool { get }
    func connect(device index: Int, roller: Roller, hooks: AdapterHooks) async throws -> any SyncAdapter
    func put(_ path: String, _ data: Data) async throws
    func remove(_ path: String) async throws
    func data(_ path: String) async throws -> Data?
    func snapshot() async throws -> [String: Data]
    func tearDown() async
}

/// The in-memory server with a random capability set per device.
final class InMemoryBackend: FuzzBackend, @unchecked Sendable {
    let server = InMemoryRemoteServer()
    private var interleaving = true

    var allowsInterleaving: Bool { interleaving }

    func connect(device index: Int, roller: Roller, hooks: AdapterHooks) async throws -> any SyncAdapter {
        let options: [SyncCapabilities] = [
            .full, [.conditionalWrite, .changeToken, .serverSideMove], [.conditionalWrite, .contentHash], [],
        ]
        let capabilities = roller.pick(options)
        if !capabilities.contains(.conditionalWrite) { interleaving = false }
        return InMemorySyncAdapter(server: server, capabilities: capabilities, hooks: hooks)
    }

    func put(_ path: String, _ data: Data) async throws { await server.put(path, data) }
    func remove(_ path: String) async throws { await server.remove(path) }
    func data(_ path: String) async throws -> Data? { await server.data(path) }
    func snapshot() async throws -> [String: Data] { await server.snapshot }
    func tearDown() async {}
}

final class FuzzScenario: @unchecked Sendable {
    let seed: UInt64
    let steps: Int
    let roller: Roller
    let ledger = Ledger()
    var user: FuzzUser
    let backend: any FuzzBackend
    let clock: TestClock
    var devices: [TestDevice] = []
    private var allowInterleaving = false
    /// Called before every quiet round; against a real server it waits for the server's own clock to move on.
    var pauseBeforeQuietRound: (@Sendable () async -> Void)?

    init(seed: UInt64, steps: Int, backend: any FuzzBackend = InMemoryBackend(), clock: TestClock = TestClock()) {
        self.seed = seed
        self.steps = steps
        self.backend = backend
        let roller = Roller(seed: seed &* 0x9E37_79B9 &+ 17)
        self.roller = roller
        user = FuzzUser(ledger: ledger, roller: roller)
        self.clock = clock
    }

    func run() async -> [String] {
        do {
            let count = 2 + roller.int(2)
            let names = ["Mac", "Phone", "Pad"]
            for index in 0..<count {
                let hooks = AdapterHooks()
                let adapter = try await backend.connect(device: index, roller: roller, hooks: hooks)
                devices.append(
                    TestDevice(
                        names[index], clock: clock, adapter: FaultInjectingAdapter(adapter, hooks: hooks), hooks: hooks)
                )
            }
            allowInterleaving = backend.allowsInterleaving
            ledger.log("seed \(seed): \(count) devices, interleaving \(allowInterleaving)")
        } catch {
            return ["setup failed: \(error)"]
        }
        for step in 0..<steps {
            await perform(step: step)
        }
        let violations = await settleAndCheck()
        await backend.tearDown()
        return violations
    }

    // MARK: Steps

    private func perform(step: Int) async {
        let device = roller.pick(devices)
        switch roller.int(100) {
        case 0..<38: await userEdit(device)
        case 38..<46: await userDelete(device)
        case 46..<52: await userRename(device)
        case 52..<60: await remoteClient()
        default: await syncStep(device, step: step)
        }
    }

    private func userEdit(_ device: TestDevice) async {
        let path = user.randomPath()
        let new = user.edit(path, current: await device.local.data(path))
        await device.local.put(path, new)
        ledger.log("\(device.name) edits \(path) -> \(Ledger.tokens(in: new).sorted().joined(separator: ","))")
    }

    private func userDelete(_ device: TestDevice) async {
        let path = user.randomPath()
        guard let data = await device.local.data(path) else { return }
        user.deleted(data)
        await device.local.remove(path)
        ledger.log("\(device.name) deletes \(path)")
    }

    private func userRename(_ device: TestDevice) async {
        let path = user.randomPath()
        guard let data = await device.local.data(path) else { return }
        let candidates = (FuzzPaths.isMarkdown(path) ? FuzzPaths.markdown : FuzzPaths.binary).filter { $0 != path }
        let target =
            roller.chance(50)
            ? roller.pick(candidates) : "Moved/\(roller.int(5))" + (path.hasSuffix(".md") ? ".md" : ".bin")
        if let existing = await device.local.data(target) { user.deleted(existing) }
        await device.local.put(target, data)
        await device.local.remove(path)
        ledger.log("\(device.name) renames \(path) -> \(target)")
    }

    /// A client that is not under test (web, script) changes the server directly.
    private func remoteClient() async {
        let path = user.randomPath()
        if roller.chance(25) {
            guard let data = try? await backend.data(path) else { return }
            user.deleted(data)
            try? await backend.remove(path)
            ledger.log("client deletes \(path) on the server")
        } else {
            await clientEdit(path)
            ledger.log("client edits \(path) on the server")
        }
    }

    private func clientEdit(_ path: String) async {
        await Self.clientEdit(path, backend: backend, user: user, ledger: ledger)
    }

    /// A write of the other client can fail (the server is real); then the edit did not happen, so its content
    /// is not owed to anybody.
    static func clientEdit(_ path: String, backend: any FuzzBackend, user: FuzzUser, ledger: Ledger) async {
        let current = try? await backend.data(path)
        let new = user.edit(path, current: current)
        ledger.log("    client writes \(path): \(Ledger.tokens(in: new).sorted().joined(separator: ","))")
        do {
            try await backend.put(path, new)
        } catch {
            ledger.markRemoved(Ledger.tokens(in: new))
            ledger.log("  (the client's write failed: \(error))")
        }
    }

    private func syncStep(_ device: TestDevice, step: Int) async {
        let faulty = roller.chance(35)
        if faulty {
            let roller = self.roller
            device.hooks.setFault { _, _ in
                if roller.chance(7) { return .networkBefore }
                if roller.chance(7) { return .networkAfter }
                return nil
            }
        }
        if allowInterleaving && roller.chance(30) {
            let user = self.user
            let backend = self.backend
            let ledger = self.ledger
            let flag = OnceFlag()
            device.hooks.setInterleave { operation, path in
                guard operation == "write" || operation == "delete", !path.isEmpty, flag.take() else { return }
                ledger.log("  (during sync) client edits \(path) on the server")
                await FuzzScenario.clientEdit(path, backend: backend, user: user, ledger: ledger)
            }
        }
        let userEditsDuringSync = roller.chance(25)
        let before = await device.local.files
        if userEditsDuringSync {
            let user = self.user
            let roller = self.roller
            let ledger = self.ledger
            let name = device.name
            await device.local.setBeforeOperation { store, operation in
                guard operation == "read" || operation == "write" || operation == "trash", roller.chance(4) else {
                    return
                }
                let path = user.randomPath()
                ledger.log("  (during sync) \(name) user edits \(path)")
                let new = user.edit(path, current: await store.data(path))
                ledger.log("    \(name) writes \(path): \(Ledger.tokens(in: new).sorted().joined(separator: ","))")
                await store.put(path, new)
            }
        }
        ledger.log("\(device.name) syncs\(faulty ? " with failures" : "")")
        do {
            let report = try await device.sync(advance: Double(roller.int(3)))
            ledger.log("  -> \(summary(report))")
        } catch let error as SyncAdapterError {
            ledger.log("  -> stopped: \(error)")
        } catch {
            ledger.log("  -> UNEXPECTED ERROR \(error)")
            unexpected.append("\(device.name) sync threw \(error)")
        }
        device.hooks.setFault(nil)
        device.hooks.setInterleave(nil)
        await device.local.setBeforeOperation(nil)
        if !userEditsDuringSync { await checkHistory(of: device, before: before) }
    }

    /// Every version that a synchronization replaced or removed on a device can be found in its history: the
    /// content of a file before the run is still in the file, in another file (a move), or in the history.
    private func checkHistory(of device: TestDevice, before: [String: InMemoryLocalStore.Item]) async {
        let after = await device.local.files
        let afterHashes = Set(after.values.map { ContentHash.sha256Hex($0.data) })
        var historyHashes: Set<String> = []
        for path in (try? await device.versions.paths()) ?? [] {
            for version in (try? await device.versions.versions(of: path)) ?? [] { historyHashes.insert(version.hash) }
        }
        for (path, item) in before.sorted(by: { $0.key < $1.key }) where after[path]?.data != item.data {
            let hash = ContentHash.sha256Hex(item.data)
            if !afterHashes.contains(hash) && !historyHashes.contains(hash) {
                historyViolations.append("\(device.name): the version of \(path) before the run is not in the history")
            }
        }
    }

    private var historyViolations: [String] = []

    /// Every version in the index of a device has its content.
    private func historyIndexProblems(of device: TestDevice) async -> [String] {
        var problems: [String] = []
        for path in (try? await device.versions.paths()) ?? [] {
            for version in (try? await device.versions.versions(of: path)) ?? [] {
                let content = try? await device.versions.data(for: version)
                if content == nil { problems.append("\(device.name): history version of \(path) has no content") }
            }
        }
        return problems
    }

    private var unexpected: [String] = []

    private func summary(_ report: SyncReport) -> String {
        var parts: [String] = []
        func add(_ name: String, _ items: [String]) { if !items.isEmpty { parts.append("\(name) \(items)") } }
        add("up", report.uploaded)
        add("down", report.downloaded)
        add("delRemote", report.deletedRemote)
        add("delLocal", report.deletedLocal)
        add("moved", report.moved.map { "\($0.from)->\($0.to)" })
        add("merged", report.merged)
        add("conflicts", report.conflicts.map { "\($0.path)=>\($0.copyPath)" })
        add("failed", report.failed.map { "\($0.path): \($0.message)" })
        add("deferred", report.deferred)
        return parts.isEmpty ? "no changes" : parts.joined(separator: "; ")
    }

    // MARK: Invariants

    private func settleAndCheck() async -> [String] {
        var violations = unexpected + historyViolations
        ledger.log("--- network is quiet, settling")
        var settled = false
        for round in 0..<10 where !settled {
            settled = true
            await pauseBeforeQuietRound?()
            for device in devices {
                do {
                    let report = try await device.sync(advance: 3)
                    ledger.log("round \(round) \(device.name): \(summary(report))")
                    if !report.madeNoChanges || !report.failed.isEmpty || !report.deferred.isEmpty { settled = false }
                    for failure in report.failed {
                        violations.append("\(device.name) failed on \(failure.path): \(failure.message)")
                    }
                } catch {
                    violations.append("\(device.name) sync threw \(error) with a healthy network")
                    settled = false
                }
            }
        }
        if !settled { violations.append("no convergence after 10 quiet rounds") }

        let serverFiles = (try? await backend.snapshot()) ?? [:]
        var present: Set<String> = []
        for data in serverFiles.values { present.formUnion(Ledger.tokens(in: data)) }
        for device in devices {
            let files = await device.local.files.mapValues(\.data)
            if files != serverFiles {
                let extra = Set(files.keys).symmetricDifference(Set(serverFiles.keys)).sorted()
                let different = files.keys.filter { serverFiles[$0] != nil && serverFiles[$0] != files[$0] }.sorted()
                violations.append(
                    "\(device.name) differs from the server: paths \(extra), different content \(different)")
            }
            for data in files.values { present.formUnion(Ledger.tokens(in: data)) }
            for item in await device.local.trashed { present.formUnion(Ledger.tokens(in: item.data)) }
            for record in await device.history.records { present.formUnion(Ledger.tokens(in: record.data)) }
        }
        for device in devices { violations += await historyIndexProblems(of: device) }
        let lost = ledger.all.subtracting(ledger.removed).subtracting(present).sorted()
        if !lost.isEmpty {
            violations.append("lost content: \(lost.prefix(10))")
            for (path, data) in serverFiles.sorted(by: { $0.key < $1.key }) {
                violations.append("  server \(path): \(Ledger.tokens(in: data).sorted().joined(separator: ","))")
            }
        }
        return violations
    }
}
