import Foundation
import Testing

@testable import Note62dKit

/// The write-back used directly, with a working copy made by hand, so that what happens between two steps can be
/// controlled.
private struct Harness {
    let env: Env
    let copy: ACPWorkingCopy
    var writeBack: ACPWriteBack

    init(
        _ env: Env, adjust: (inout ACPConfiguration) -> Void = { _ in }, prepare: (URL) throws -> Void = { _ in }
    ) throws {
        self.env = env
        try prepare(env.root)
        var limits = env.server.configuration.acp
        adjust(&limits)
        let service = env.server.services[0]
        let policy = try ACPViewPolicy(vault: service.vault, serverExclusions: [], clientExclusions: [])
        copy = try ACPWorkingCopy(policy: policy, limits: limits, workDirectory: env.workFolder)
        writeBack = ACPWriteBack(
            service: service, tokenName: "agent-writer", agentName: "agent", limits: limits, log: { _ in })
        writeBack.clock = { Date(timeIntervalSince1970: 0) }
    }

    func agentWrites(_ path: String, _ text: String) throws {
        try text.write(to: copy.url(of: path), atomically: false, encoding: .utf8)
    }

    func vaultText(_ path: String) -> String? {
        try? String(contentsOf: env.root.appendingPathComponent(path), encoding: .utf8)
    }

    func vaultHas(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: env.root.appendingPathComponent(path).path)
    }
}

struct ACPWriteBackConflictTests {
    @Test(.timeLimit(.minutes(1))) func aNoteChangedBetweenTheCheckAndTheCommitIsKeptAsAConflictCopy() async throws {
        let env = try await Env.withAgent()
        var harness = try Harness(env)
        let root = env.root
        harness.writeBack.beforeCommit = { _ in
            // Another client gets in between the check and the commit.
            try? "# Plán\n\nchanged by somebody else, and longer\n".write(
                to: root.appendingPathComponent("Plán.md"), atomically: false, encoding: .utf8)
        }
        try harness.agentWrites("Plán.md", "# Plán\n\nthe agent's version\n")
        let first = await harness.writeBack.apply(harness.copy, final: false)
        #expect(first.conflicts == 1 && first.written == 0)
        // Looked at once: the next turn does not apply it again, but the end of the session still saves it.
        harness.writeBack.beforeCommit = { _ in }
        let second = await harness.writeBack.apply(harness.copy, final: false)
        #expect(second.conflicts == 0)
        let last = await harness.writeBack.apply(harness.copy, final: true)
        #expect(last.failed == 0)
        #expect(harness.vaultText("Plán.md")?.contains("somebody else") == true)
        let saved = harness.vaultText("Plán (konflikt agent 1970-01-01 0000).md")
        #expect(saved == "# Plán\n\nthe agent's version\n")
    }

    @Test(.timeLimit(.minutes(1))) func aConflictNameNextToALockedNoteIsNotUsed() async throws {
        let env = try await Env.withAgent()
        let harness = try Harness(env)
        // A locked note has the name the conflict copy would get; a readable note beside it would shadow it.
        try Env.write(
            env.root, "Plán (konflikt agent 1970-01-01 0000).md.n62lock", "N62LOCK 1 cipher")
        try "# Plán\n\nsomebody else\n".write(
            to: env.root.appendingPathComponent("Plán.md"), atomically: false, encoding: .utf8)
        try harness.agentWrites("Plán.md", "# Plán\n\nthe agent's version\n")
        let report = await harness.writeBack.apply(harness.copy, final: true)
        #expect(report.conflicts == 1 && report.failed == 0)
        #expect(!harness.vaultHas("Plán (konflikt agent 1970-01-01 0000).md"))
        #expect(harness.vaultText("Plán (konflikt agent 1970-01-01 0000 2).md") == "# Plán\n\nthe agent's version\n")
    }

    @Test(.timeLimit(.minutes(1))) func theLimitCountsWrittenNotesNotThePathsThatWereLookedAt() async throws {
        let env = try await Env.withAgent()
        let harness = try Harness(
            env, adjust: { $0.maxChangesPerSession = 3 },
            prepare: { root in
                for name in ["A", "B", "C"] { try Env.write(root, "\(name).md", "# \(name)\n") }
            })
        // Three notes are touched without a change of content, and a fourth one really changes.
        for name in ["A", "B", "C"] { try harness.agentWrites("\(name).md", "# \(name)\n") }
        try harness.agentWrites("Ostatní.md", "# Ostatní\n\nthe agent's text\n")
        let report = await harness.writeBack.apply(harness.copy, final: true)
        #expect(report.written == 1 && report.refused == 0)
        #expect(harness.vaultText("Ostatní.md") == "# Ostatní\n\nthe agent's text\n")
        #expect(harness.copy.applied == 1)
    }

    @Test(.timeLimit(.minutes(1))) func theLimitStillStopsTheNotesThatWouldBeOver() async throws {
        let env = try await Env.withAgent()
        let harness = try Harness(env, adjust: { $0.maxChangesPerSession = 1 })
        try harness.agentWrites("Ostatní.md", "# one\n")
        try harness.agentWrites("Plán.md", "# two\n")
        let report = await harness.writeBack.apply(harness.copy, final: true)
        #expect(report.written == 1 && report.refused == 1)
        #expect(harness.vaultText("Plán.md")?.contains("# two") == false)
    }
}
