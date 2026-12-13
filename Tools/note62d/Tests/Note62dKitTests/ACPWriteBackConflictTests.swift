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

    var auditText: String {
        let url = env.base.appendingPathComponent("index-state").appendingPathComponent("audit.log")
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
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

    @Test(.timeLimit(.minutes(1))) func aNoteLockedBeforeTheCommitIsNotWrittenAndLeavesNoHistory() async throws {
        let env = try await Env.withAgent()
        var harness = try Harness(env)
        let root = env.root
        harness.writeBack.beforeCommit = { _ in
            // Another client locks the note: the plain text must not replace it and must not stay in the history.
            try? Data("N62LOCK 1 cipher".utf8).write(to: root.appendingPathComponent("Plán.md.n62lock"))
        }
        try harness.agentWrites("Plán.md", "# Plán\n\nthe agent's version\n")
        let report = await harness.writeBack.apply(harness.copy, final: true)
        #expect(report.written == 0 && report.refused >= 1)
        #expect(harness.vaultText("Plán.md")?.contains("agent's version") == false)
        let kept = try await env.server.services[0].agentHistory.paths()
        #expect(!kept.contains("Plán.md"))
    }

    @Test(.timeLimit(.minutes(1))) func goneAttachmentsDoNotTakeThePlaceOfDeletedNotes() async throws {
        let env = try await Env.withAgent()
        let harness = try Harness(
            env, adjust: { $0.maxDeletesPerSync = 2 },
            prepare: { root in
                for index in 1...5 { try Data([1, 2, 3]).write(to: root.appendingPathComponent("Att\(index).png")) }
                try Env.write(root, "Zed/One.md", "# One\n")
                try Env.write(root, "Zed/Two.md", "# Two\n")
            })
        for index in 1...5 { try FileManager.default.removeItem(at: harness.copy.url(of: "Att\(index).png")) }
        try FileManager.default.removeItem(at: harness.copy.url(of: "Zed"))
        let report = await harness.writeBack.apply(harness.copy, final: true)
        #expect(report.deleted == 2 && report.refused == 0)
        #expect(!harness.vaultHas("Zed/One.md") && !harness.vaultHas("Zed/Two.md"))
        #expect(!harness.auditText.contains("more than 2 deletions"))
    }

    @Test(.timeLimit(.minutes(1))) func theConflictCopyOfALongNameIsStillSaved() async throws {
        let env = try await Env.withAgent()
        for stem in [String(repeating: "a", count: 250), String(repeating: "漢", count: 80)] {
            let name = "\(stem).md"
            let harness = try Harness(env, prepare: { root in try Env.write(root, name, "# original\n") })
            try "# changed by somebody else\n".write(
                to: env.root.appendingPathComponent(name), atomically: false, encoding: .utf8)
            try harness.agentWrites(name, "# the agent\n")
            let report = await harness.writeBack.apply(harness.copy, final: true)
            #expect(report.conflicts == 1 && report.failed == 0)
            let names = try FileManager.default.contentsOfDirectory(atPath: env.root.path)
            let saved = names.filter { $0.contains("konflikt") && $0.hasPrefix(String(stem.prefix(30))) }
            #expect(saved.count == 1)
            #expect(saved.allSatisfy { $0.utf8.count <= 255 })
            for name in saved { try FileManager.default.removeItem(at: env.root.appendingPathComponent(name)) }
        }
    }

    @Test(.timeLimit(.minutes(1))) func aFileOverTheLimitIsNotCopiedWhateverItsSizeWas() async throws {
        let env = try await Env.withAgent()
        let harness = try Harness(env)
        let folder = env.base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let big = folder.appendingPathComponent("Big.md")
        try Data(repeating: 0x61, count: 100).write(to: big)
        let small = folder.appendingPathComponent("Small.md")
        try Data(repeating: 0x61, count: 10).write(to: small)
        let tooBig = try harness.copy.copyFile(big, to: "Big.md", limit: 50)
        let fits = try harness.copy.copyFile(small, to: "Small.md", limit: 50)
        #expect(tooBig == nil)
        #expect(!FileManager.default.fileExists(atPath: harness.copy.url(of: "Big.md").path))
        #expect(fits == 10)
    }

    @Test(.timeLimit(.minutes(1))) func aRevocationStopsABatchThatIsRunning() async throws {
        let env = try await Env.withAgent()
        var harness = try Harness(
            env,
            prepare: { root in
                for name in ["A", "B", "C"] { try Env.write(root, "\(name).md", "# \(name)\n") }
            })
        let live = Flag(true)
        harness.writeBack.authorized = { live.value }
        harness.writeBack.beforeCommit = { path in if path == "B.md" { live.value = false } }
        for name in ["A", "B", "C"] { try harness.agentWrites("\(name).md", "# \(name) by the agent\n") }
        let report = await harness.writeBack.apply(harness.copy, final: true)
        #expect(report.written == 1)
        #expect(harness.vaultText("A.md") == "# A by the agent\n")
        #expect(harness.vaultText("B.md") == "# B\n")
        #expect(harness.vaultText("C.md") == "# C\n")
        // Not a conflict: nothing of it is saved next to the notes, and the audit log names what was dropped.
        let names = try FileManager.default.contentsOfDirectory(atPath: env.root.path)
        #expect(!names.contains { $0.contains("konflikt") })
        #expect(harness.auditText.contains("the token was revoked"))
    }

    @Test(.timeLimit(.minutes(1))) func aRevocationBeforeTheFolderIsMadeCreatesNothing() async throws {
        let env = try await Env.withAgent()
        var harness = try Harness(env)
        let live = Flag(true)
        harness.writeBack.authorized = { live.value }
        harness.writeBack.beforeCommit = { _ in live.value = false }
        try FileManager.default.createDirectory(
            at: harness.copy.url(of: "Fresh"), withIntermediateDirectories: false)
        try harness.agentWrites("Fresh/New.md", "# New\n")
        _ = await harness.writeBack.apply(harness.copy, final: true)
        #expect(!harness.vaultHas("Fresh"))
    }

    @Test(.timeLimit(.minutes(1))) func aNoteTheAgentMadeAgainIsNotDeleted() async throws {
        let env = try await Env.withAgent()
        var harness = try Harness(env)
        let copy = harness.copy
        try FileManager.default.removeItem(at: copy.url(of: "Plán.md"))
        harness.writeBack.beforeCommit = { path in
            // The agent puts the file back between the look at it and the deletion.
            try? "# back\n".write(to: copy.url(of: path), atomically: false, encoding: .utf8)
        }
        let report = await harness.writeBack.apply(copy, final: false)
        #expect(report.deleted == 0)
        #expect(harness.vaultHas("Plán.md"))
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Bool
    init(_ value: Bool) { current = value }
    var value: Bool {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}
