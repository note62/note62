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

final class FuzzScenario: @unchecked Sendable {
    let seed: UInt64
    let steps: Int
    let roller: Roller
    let ledger = Ledger()
    let user: FuzzUser
    let server = InMemoryRemoteServer()
    let clock = TestClock()
    var devices: [TestDevice] = []
    private let allowInterleaving: Bool

    init(seed: UInt64, steps: Int) {
        self.seed = seed
        self.steps = steps
        let roller = Roller(seed: seed &* 0x9E37_79B9 &+ 17)
        self.roller = roller
        user = FuzzUser(ledger: ledger, roller: roller)
        let options: [SyncCapabilities] = [
            .full, [.conditionalWrite, .changeToken, .serverSideMove], [.conditionalWrite, .contentHash], [],
        ]
        let count = 2 + roller.int(2)
        var picked: [SyncCapabilities] = []
        for _ in 0..<count { picked.append(roller.pick(options)) }
        // A server that cannot refuse stale writes is only safe when nobody writes in the middle of a run.
        allowInterleaving = picked.allSatisfy { $0.contains(.conditionalWrite) }
        let names = ["Mac", "Phone", "Pad"]
        var created: [TestDevice] = []
        for index in 0..<count {
            created.append(TestDevice(names[index], server: server, clock: clock, capabilities: picked[index]))
        }
        devices = created
        let described = (0..<count).map { "\(names[$0])=\(picked[$0].rawValue)" }.joined(separator: " ")
        ledger.log("seed \(seed): devices \(described)")
    }

    func run() async -> [String] {
        for step in 0..<steps {
            await perform(step: step)
        }
        return await settleAndCheck()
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
        ledger.log("\(device.name) edits \(path)")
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
            guard let data = await server.data(path) else { return }
            user.deleted(data)
            await server.remove(path)
            ledger.log("client deletes \(path) on the server")
        } else {
            await server.put(path, user.edit(path, current: await server.data(path)))
            ledger.log("client edits \(path) on the server")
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
            let server = self.server
            let ledger = self.ledger
            let flag = OnceFlag()
            device.hooks.setInterleave { operation, path in
                guard operation == "write" || operation == "delete", !path.isEmpty, flag.take() else { return }
                ledger.log("  (during sync) client edits \(path) on the server")
                await server.put(path, user.edit(path, current: await server.data(path)))
            }
        }
        if roller.chance(25) {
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
                await store.put(path, user.edit(path, current: await store.data(path)))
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
    }

    private var unexpected: [String] = []

    private func summary(_ report: SyncReport) -> String {
        "up \(report.uploaded.count) down \(report.downloaded.count) delR \(report.deletedRemote.count) "
            + "delL \(report.deletedLocal.count) moved \(report.moved.count) merged \(report.merged.count) "
            + "conflicts \(report.conflicts.count) failed \(report.failed.count) deferred \(report.deferred.count)"
    }

    // MARK: Invariants

    private func settleAndCheck() async -> [String] {
        var violations = unexpected
        ledger.log("--- network is quiet, settling")
        var settled = false
        for round in 0..<10 where !settled {
            settled = true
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

        let serverFiles = await server.snapshot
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
        let lost = ledger.all.subtracting(ledger.removed).subtracting(present).sorted()
        if !lost.isEmpty { violations.append("lost content: \(lost.prefix(10))") }
        return violations
    }
}
