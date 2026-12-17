import Foundation
import Testing
import VaultKit

@testable import IndexKit

/// Moving and renaming locked notes in an unlocked session (docs/16, "Přejmenování a přesun jiných poznámek"): their
/// text is read in memory, the links in them and to them are fixed, and what is written back is encrypted.
///
/// The "encryption" of the tests is a reversible scrambling of the bytes (`FakeLocks`), enough to see that no readable
/// text is on the disk; the real one is tested in SharedUI, with LockKit.
final class FakeLocks: LockedNoteAccess, @unchecked Sendable {
    let root: URL
    private let lock = NSLock()
    private(set) var reads = 0
    private(set) var writes = 0
    /// Notes whose write fails (a disk that fails in the middle of an operation).
    var failingWrites: Set<String> = []

    init(root: URL) { self.root = root }

    static func scramble(_ data: Data) -> Data {
        Data("N62FAKE\n".utf8) + Data(data.map { $0 ^ 0x5A }.reversed())
    }

    static func unscramble(_ data: Data) -> Data? {
        let head = Data("N62FAKE\n".utf8)
        guard data.starts(with: head) else { return nil }
        return Data(data.dropFirst(head.count).reversed().map { $0 ^ 0x5A })
    }

    private func url(_ path: String) -> URL { root.appendingPathComponent(path + ".n62lock") }

    /// Stores a note locked, as the app would after "Chránit heslem".
    func seed(_ path: String, _ text: String) throws {
        try FileManager.default.createDirectory(
            at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.scramble(Data(text.utf8)).write(to: url(path))
    }

    func read(_ path: String) throws -> (text: String, hasBOM: Bool) {
        lock.withLock { reads += 1 }
        guard let data = try? Data(contentsOf: url(path)) else { throw VaultError.notFound(path) }
        guard let plain = Self.unscramble(data) else { throw VaultError.notUTF8(path) }
        guard let text = NoteText.decode(plain) else { throw VaultError.notUTF8(path) }
        return (text, plain.starts(with: [0xEF, 0xBB, 0xBF]))
    }

    /// Files a note links to as the host reads them: every `(destination)`, also over several lines, as stored.
    func linkedFiles(in text: String, of note: String) throws -> [String] {
        var result: [String] = []
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "("), let close = rest[open...].firstIndex(of: ")") {
            let target = rest[rest.index(after: open)..<close].trimmingCharacters(in: .whitespacesAndNewlines)
            rest = rest[rest.index(after: close)...]
            guard !target.isEmpty, !target.contains(" ") else { continue }
            let path = VaultPath.join(VaultPath.parent(of: note), target)
            result.append(FileManager.default.fileExists(atPath: url(path).path) ? path + ".n62lock" : path)
        }
        return result
    }

    /// Files a note includes with `!include <path>` lines (relative to the file that has them), at any depth, as stored.
    func includedFiles(in text: String, of note: String) throws -> [String] {
        var result: [String] = []
        func walk(_ text: String, of note: String) {
            // Like the host: a diagram file is one diagram, in a note only the fenced blocks count.
            let isDiagram = note.hasSuffix(".puml")
            var inFence = false
            for line in text.split(separator: "\n") {
                if line.hasPrefix("```") {
                    inFence.toggle()
                    continue
                }
                guard line.hasPrefix("!include "), isDiagram || inFence else { continue }
                let path = VaultPath.join(VaultPath.parent(of: note), String(line.dropFirst(9)))
                let isLocked = FileManager.default.fileExists(atPath: url(path).path)
                let stored = isLocked ? path + ".n62lock" : path
                // Each file is visited once: a cycle of includes ends here.
                guard !result.contains(stored) else { continue }
                result.append(stored)
                let data = try? Data(contentsOf: isLocked ? url(path) : root.appendingPathComponent(path))
                let plain = isLocked ? data.flatMap(Self.unscramble) : data
                if let plain, let content = String(bytes: plain, encoding: .utf8) { walk(content, of: path) }
            }
        }
        walk(text, of: note)
        return result
    }

    func replace(_ path: String, with text: String, bom: Bool, ifUnchangedFrom expected: String) throws {
        guard try NoteText.normalized(read(path).text) == NoteText.normalized(expected) else {
            throw VaultError.conflict(path)
        }
        if failingWrites.contains(path) { throw VaultError.io(path: path, message: "disk full") }
        lock.withLock { writes += 1 }
        try Self.scramble(Data((bom ? [0xEF, 0xBB, 0xBF] : []) + Array(text.utf8))).write(
            to: url(path), options: .atomic)
    }
}

// swiftlint:disable large_tuple
struct LockedNoteRefactorTests {
    /// A vault with `files`, the locked notes `locked` and protected attachments `protected` (their bytes are
    /// scrambled), and a refactor that reads the locked notes through ``FakeLocks``.
    private func fixture(
        files: [String: String] = [:], locked: [String: String] = [:], protected: [String: String] = [:]
    ) throws -> (fx: LinkFixture, locks: FakeLocks, refactor: LinkRefactor) {
        let fx = try LinkFixture(files: files)
        let locks = FakeLocks(root: fx.env.root)
        for (path, text) in locked { try locks.seed(path, text) }
        for (path, text) in protected {
            try FileManager.default.createDirectory(
                at: URL(fileURLWithPath: fx.env.path(path)).deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try FakeLocks.scramble(Data(text.utf8)).write(to: URL(fileURLWithPath: fx.env.path(path + ".n62lock")))
        }
        return (fx, locks, LinkRefactor(vault: fx.env.vault, index: fx.index, locked: locks))
    }

    private func lockedText(_ locks: FakeLocks, _ path: String) throws -> String { try locks.read(path).text }

    @Test func movingALockedNoteFixesTheRelativeLinksInsideIt() async throws {
        let (fx, locks, refactor) = try fixture(
            files: ["Work/Plan.md": "Plan\n", "Inbox/Other.md": "Other\n"],
            locked: ["Inbox/Secret.md": "See [plan](../Work/Plan.md), [[Other]] and [o](Other.md).\n"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        #expect(plan.moves.map(\.from) == ["Inbox/Secret.md.n62lock"])
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
        #expect(plan.edits.map(\.path) == ["Inbox/Secret.md"])
        #expect(plan.edits.first?.isLocked == true)

        let receipt = try refactor.apply(plan)
        #expect(receipt.lockedEditedPaths == ["Archive/Secret.md.n62lock"])
        #expect(receipt.editedPaths.isEmpty, "The index is not told about a locked note")
        #expect(
            try lockedText(locks, "Archive/Secret.md")
                == "See [plan](../Work/Plan.md), [[Other]] and [o](../Inbox/Other.md).\n")
        #expect(!fx.env.exists("Inbox/Secret.md.n62lock"))
        #expect(!fx.env.exists("Inbox/Secret.md") && !fx.env.exists("Archive/Secret.md"))
    }

    @Test func movedTextIsNeverReadableOnTheDisk() async throws {
        let (fx, _, refactor) = try fixture(
            files: ["Work/Plan.md": "Plan\n"],
            locked: ["Inbox/Secret.md": "MARKER-TEXT-777 [plan](../Work/Plan.md)\n"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        try refactor.apply(plan)
        try await fx.indexer.sync()
        for (path, data) in try fx.contents() where path.hasSuffix(".n62lock") {
            #expect((String(bytes: data, encoding: .utf8) ?? "").contains("MARKER-TEXT-777") == false, "\(path)")
        }
        let hits = try await fx.index.search("MARKER-TEXT-777", limit: 5)
        #expect(hits.isEmpty)
    }

    @Test func linksToALockedNoteAreFixedInPlainAndLockedNotes() async throws {
        let (fx, locks, refactor) = try fixture(
            files: [
                "Plain.md": "By path [x](Inbox/Secret.md), by name [[Secret]].\n",
                "Inbox/Beside.md": "[b](Secret.md)\n",
            ],
            locked: [
                "Other/Locked.md": "To it: [s](../Inbox/Secret.md) and [[Secret]].\n", "Inbox/Secret.md": "Body\n",
            ])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        let receipt = try refactor.apply(plan)
        #expect(try fx.text("Plain.md") == "By path [x](Archive/Secret.md), by name [[Secret]].\n")
        #expect(try fx.text("Inbox/Beside.md") == "[b](../Archive/Secret.md)\n")
        #expect(try lockedText(locks, "Other/Locked.md") == "To it: [s](../Archive/Secret.md) and [[Secret]].\n")
        #expect(receipt.lockedEditedPaths == ["Other/Locked.md.n62lock"])
        #expect(Set(receipt.editedPaths) == ["Plain.md", "Inbox/Beside.md"])
    }

    @Test func renamingALockedNoteRewritesTheLinksToItsName() async throws {
        let (fx, locks, refactor) = try fixture(
            files: ["Plain.md": "[[Secret]] and [[Secret|alias]] and [t](Secret.md).\n"],
            locked: ["Secret.md": "Self [[Secret]].\n", "Friend.md": "Hi [[Secret]].\n"])
        try await fx.sync()
        let plan = try await refactor.planRename("Secret.md.n62lock", to: "Renamed.md.n62lock")
        #expect(plan.moves.map(\.to) == ["Renamed.md.n62lock"])
        try refactor.apply(plan)
        #expect(try fx.text("Plain.md") == "[[Renamed]] and [[Renamed|alias]] and [t](Renamed.md).\n")
        #expect(try lockedText(locks, "Renamed.md") == "Self [[Renamed]].\n")
        #expect(try lockedText(locks, "Friend.md") == "Hi [[Renamed]].\n")
        #expect(!fx.env.exists("Secret.md.n62lock"))
    }

    @Test func anAttachmentOnlyTheLockedNoteUsesGoesWithIt() async throws {
        let (fx, locks, refactor) = try fixture(
            files: ["Inbox/Plain.md": "No images\n"],
            locked: [
                "Inbox/Secret.md": "![a](attachments/mine.png) and ![b](attachments/shared.png) and ![[mine.png]]\n",
                "Inbox/Friend.md": "![b](attachments/shared.png)\n",
            ],
            protected: ["Inbox/attachments/mine.png": "PNG-ONE", "Inbox/attachments/shared.png": "PNG-TWO"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        #expect(
            plan.moves.map(\.to).sorted() == ["Archive/Secret.md.n62lock", "Archive/attachments/mine.png.n62lock"])
        try refactor.apply(plan)
        #expect(fx.env.exists("Archive/attachments/mine.png.n62lock"))
        #expect(!fx.env.exists("Inbox/attachments/mine.png.n62lock"))
        #expect(fx.env.exists("Inbox/attachments/shared.png.n62lock"), "Another locked note uses it")
        // The links still reach the files from the new place: the relative path is the same.
        let text = try lockedText(locks, "Archive/Secret.md")
        #expect(text.contains("![a](attachments/mine.png)"))
        #expect(text.contains("![b](../Inbox/attachments/shared.png)"))
        #expect(text.contains("![[mine.png]]"))
    }

    @Test func aPlainNoteThatLinksTheSameFileNameKeepsTheAttachmentInPlace() async throws {
        let (fx, _, refactor) = try fixture(
            files: ["Inbox/Plain.md": "![x](attachments/mine.png)\n"],
            locked: ["Inbox/Secret.md": "![a](attachments/mine.png)\n"],
            protected: ["Inbox/attachments/mine.png": "PNG"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
    }

    @Test func movingAFolderWithLockedNotesFixesLinksInAndToThem() async throws {
        let (fx, locks, refactor) = try fixture(
            files: ["Plain.md": "[[Inner]] [i](Box/Inner.md) [s](Box/Secret.md)\n", "Box/Inner.md": "In\n"],
            locked: ["Box/Secret.md": "[p](../Plain.md) [i](Inner.md)\n"],
            protected: ["Box/attachments/pic.png": "PNG"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Box", to: "Deep/Box")
        #expect(plan.moves.map(\.to) == ["Deep/Box"])
        try refactor.apply(plan)
        #expect(try fx.text("Plain.md") == "[[Inner]] [i](Deep/Box/Inner.md) [s](Deep/Box/Secret.md)\n")
        #expect(try lockedText(locks, "Deep/Box/Secret.md") == "[p](../../Plain.md) [i](Inner.md)\n")
        #expect(fx.env.exists("Deep/Box/attachments/pic.png.n62lock"))
    }

    @Test func aLockedNoteMovedWithoutLinkChangesStillMoves() async throws {
        let (fx, locks, refactor) = try fixture(locked: ["Secret.md": "No links at all.\n"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Secret.md.n62lock", to: "Folder/Secret.md.n62lock")
        #expect(plan.edits.isEmpty)
        #expect(plan.lockedNotes == ["Secret.md"])
        try refactor.apply(plan)
        #expect(try lockedText(locks, "Folder/Secret.md") == "No links at all.\n")
    }

    @Test func aLockedNoteEditedSincePlanningIsNotMoved() async throws {
        let (fx, locks, refactor) = try fixture(locked: ["Secret.md": "Old\n"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Secret.md.n62lock", to: "Folder/Secret.md.n62lock")
        try locks.replace("Secret.md", with: "Edited meanwhile\n", bom: false, ifUnchangedFrom: "Old\n")
        #expect(throws: LinkRefactorError.planChanged("Secret.md")) { try refactor.apply(plan) }
        #expect(fx.env.exists("Secret.md.n62lock") && !fx.env.exists("Folder/Secret.md.n62lock"))
    }

    @Test func aLockedNoteRewrittenSincePlanningIsNotOverwritten() async throws {
        let (fx, locks, refactor) = try fixture(
            files: ["Work/Plan.md": "Plan\n"], locked: ["Inbox/Secret.md": "[p](../Work/Plan.md)\n"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        try locks.replace("Inbox/Secret.md", with: "Edited\n", bom: false, ifUnchangedFrom: "[p](../Work/Plan.md)\n")
        #expect(throws: LinkRefactorError.planChanged("Inbox/Secret.md")) { try refactor.apply(plan) }
        #expect(try lockedText(locks, "Inbox/Secret.md") == "Edited\n")
    }

    @Test func aLockedNoteIsNotMovedOntoAnExistingName() async throws {
        let (fx, _, refactor) = try fixture(files: ["Folder/Secret.md": "Plain twin\n"], locked: ["Secret.md": "x\n"])
        try await fx.sync()
        await #expect(throws: LinkRefactorError.destinationExists("Folder/Secret.md")) {
            try await refactor.planMove(from: "Secret.md.n62lock", to: "Folder/Secret.md.n62lock")
        }
        let (fy, _, other) = try fixture(locked: ["Secret.md": "x\n", "Folder/Secret.md": "y\n"])
        try await fy.sync()
        await #expect(throws: LinkRefactorError.destinationExists("Folder/Secret.md")) {
            try await other.planMove(from: "Secret.md.n62lock", to: "Folder/Secret.md.n62lock")
        }
    }

    @Test func theUndoPutsALockedNoteAndItsLinksBack() async throws {
        let (fx, locks, refactor) = try fixture(
            files: ["Work/Plan.md": "Plan\n", "Plain.md": "[s](Inbox/Secret.md)\n"],
            locked: ["Inbox/Secret.md": "[p](../Work/Plan.md)\n"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Deep/Secret.md.n62lock")
        let receipt = try refactor.apply(plan)
        #expect(receipt.holdsLockedText)
        let undone = try refactor.undo(receipt)
        #expect(undone.lockedEditedPaths == ["Inbox/Secret.md.n62lock"])
        #expect(try lockedText(locks, "Inbox/Secret.md") == "[p](../Work/Plan.md)\n")
        #expect(try fx.text("Plain.md") == "[s](Inbox/Secret.md)\n")
        #expect(fx.env.exists("Inbox/Secret.md.n62lock") && !fx.env.exists("Archive/Deep/Secret.md.n62lock"))
    }

    @Test func withoutAccessToLockedNotesTheyAreLeftAlone() async throws {
        let fx = try LinkFixture(files: ["Plain.md": "[[Old]]\n", "Old.md": "x\n"])
        let locks = FakeLocks(root: fx.env.root)
        try locks.seed("Locked.md", "[[Old]]\n")
        try await fx.sync()
        let plan = try await fx.refactor.planRename("Old.md", to: "New.md")
        #expect(plan.edits.map(\.path) == ["Plain.md"])
        try fx.refactor.apply(plan)
        #expect(try locks.read("Locked.md").text == "[[Old]]\n", "A locked session never reads the locked notes")
        #expect(locks.reads == 1)
    }

    @Test func aLockedNoteThatCannotBeReadIsReportedAndOthersStillMove() async throws {
        let (fx, _, refactor) = try fixture(files: ["Old.md": "x\n", "Plain.md": "[[Old]]\n"])
        try Data("garbage".utf8).write(to: URL(fileURLWithPath: fx.env.path("Broken.md.n62lock")))
        try await fx.sync()
        let plan = try await refactor.planRename("Old.md", to: "New.md")
        #expect(plan.warnings.contains { $0.kind == .unreadableNote && $0.path == "Broken.md" })
        #expect(plan.edits.map(\.path) == ["Plain.md"])
    }
    @Test func anUnreadableLockedNoteKeepsEveryAttachmentWhereItIs() async throws {
        let (fx, _, refactor) = try fixture(
            locked: ["Inbox/Secret.md": "![a](attachments/mine.png)\n"],
            protected: ["Inbox/attachments/mine.png": "PNG"])
        try Data("garbage".utf8).write(to: URL(fileURLWithPath: fx.env.path("Inbox/Broken.md.n62lock")))
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        // The broken note may link to the attachment: it is not taken for used by one note alone.
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
        #expect(plan.warnings.contains { $0.kind == .attachmentNotMoved })
    }

    @Test func aFailedWriteOfTheSecondLockedNoteRollsTheFirstBack() async throws {
        let (fx, locks, refactor) = try fixture(
            files: ["Work/Plan.md": "Plan\n"],
            locked: ["Inbox/A.md": "[p](../Work/Plan.md)\n", "Inbox/B.md": "[p](../Work/Plan.md)\n"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Work/Plan.md", to: "Archive/Deep/Plan.md")
        #expect(plan.edits.count == 2)
        locks.failingWrites = ["Inbox/B.md"]
        #expect(throws: LinkRefactorError.self) { try refactor.apply(plan) }
        #expect(try lockedText(locks, "Inbox/A.md") == "[p](../Work/Plan.md)\n")
        #expect(try lockedText(locks, "Inbox/B.md") == "[p](../Work/Plan.md)\n")
        #expect(fx.env.exists("Work/Plan.md"))
    }
    @Test func anAttachmentAnotherLockedNoteIncludesStaysWhereItIs() async throws {
        let (fx, _, refactor) = try fixture(
            locked: [
                "Inbox/Secret.md": "![d](attachments/shared.puml)\n",
                "Inbox/Friend.md": "```plantuml\n!include attachments/shared.puml\n```\n",
            ],
            protected: ["Inbox/attachments/shared.puml": "@startuml"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        // The include is no link, yet the other note depends on the file.
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
    }

    @Test func theUndoOfAnEmptyProtectedFolderNeedsTheUnlockedNotes() async throws {
        let (fx, _, refactor) = try fixture(protected: ["Box/attachments/pic.png": "PNG"])
        try await fx.sync()
        let receipt = try refactor.apply(try await refactor.planMove(from: "Box", to: "Crate"))
        #expect(receipt.usesLockedNotes)
        #expect(try refactor.undo(receipt).usesLockedNotes)
    }

    @Test func theRulesOfIgnoringAreCheckedAgainstTheStoredFile() async throws {
        let (fx, locks, _) = try fixture(locked: ["Inbox/Secret.md": "x\n", "Box/Inner.md": "y\n"])
        try await fx.sync()
        let ignoring = try Vault.open(at: fx.env.root, ignore: IgnoreRules(patterns: ["Archive/*.n62lock"]))
        let refactor = LinkRefactor(vault: ignoring, index: fx.index, locked: locks)
        // `Archive/Secret.md` is no ignored name, the file `Archive/Secret.md.n62lock` is: the note would vanish.
        await #expect(throws: LinkRefactorError.invalidDestination("Archive/Secret.md")) {
            try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        }
        await #expect(throws: LinkRefactorError.invalidDestination("Archive")) {
            try await refactor.planMove(from: "Box", to: "Archive")
        }
    }
    @Test func aFileTheMovedNoteIncludesStaysAndTheNoteIsWarned() async throws {
        let (fx, _, refactor) = try fixture(
            locked: [
                "Inbox/Secret.md": "![d](attachments/common.puml)\n```plantuml\n!include attachments/common.puml\n```\n"
            ],
            protected: ["Inbox/attachments/common.puml": "@startuml"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        // The include is relative to the note and is not rewritten: the file stays and the note is told.
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
        #expect(plan.warnings.contains { $0.kind == .attachmentNotMoved && $0.path == "Inbox/attachments/common.puml" })
        #expect(plan.warnings.contains { $0.kind == .cannotKeepLink && $0.path == "Inbox/Secret.md" })
    }

    @Test func aFileAReadableNoteIncludesStaysWhereItIs() async throws {
        let (fx, _, refactor) = try fixture(
            files: ["Inbox/Plain.md": "```plantuml\n!include attachments/shared.puml\n```\n"],
            locked: ["Inbox/Secret.md": "![d](attachments/shared.puml)\n"],
            protected: ["Inbox/attachments/shared.puml": "@startuml"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
    }

    @Test func aDiagramFileThatIncludesAnotherKeepsItInPlace() async throws {
        let (fx, _, refactor) = try fixture(
            files: ["Inbox/flow.puml": "!include attachments/common.puml\n"],
            locked: ["Inbox/Secret.md": "![c](attachments/common.puml)\n"],
            protected: ["Inbox/attachments/common.puml": "@startuml"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
    }
    @Test func aFileAProtectedDiagramIncludesStaysWhereItIs() async throws {
        let (fx, _, refactor) = try fixture(
            locked: ["Inbox/Secret.md": "![c](attachments/common.puml)\n"],
            protected: [
                "Inbox/attachments/common.puml": "@startuml",
                "Inbox/attachments/wrapper.puml": "!include common.puml\n",
            ])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        // Nobody links the protected wrapper and no note includes it, but its diagram depends on the file.
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
    }

    @Test func aLinkOverSeveralLinesCountsAsAUseOfTheAttachment() async throws {
        let (fx, _, refactor) = try fixture(
            locked: [
                "Inbox/Secret.md": "![a](attachments/shared.png)\n",
                "Inbox/Friend.md": "![shared](\nattachments/shared.png)\n",
            ],
            protected: ["Inbox/attachments/shared.png": "PNG"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        // The line-based model of the index does not list the destination of Friend, the host does.
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
    }

    @Test func aFileAStandaloneReadableDiagramIncludesStaysWhereItIs() async throws {
        let (fx, _, refactor) = try fixture(
            files: ["Inbox/attachments/wrapper.puml": "@startuml\n!include common.puml\n@enduml\n"],
            locked: ["Inbox/Secret.md": "![c](attachments/common.puml)\n"],
            protected: ["Inbox/attachments/common.puml": "@startuml"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
    }

    @Test func includesThroughProtectedFilesAreFollowedAndACycleEnds() async throws {
        let (fx, _, refactor) = try fixture(
            files: ["Inbox/Plain.md": "```plantuml\n!include attachments/wrapper.puml\n```\n"],
            locked: ["Inbox/Secret.md": "![c](attachments/common.puml)\n"],
            protected: [
                "Inbox/attachments/common.puml": "!include wrapper.puml\n",
                "Inbox/attachments/wrapper.puml": "!include common.puml\n",
            ])
        try await fx.sync()
        // The readable note includes the wrapper, which includes the file, which includes the wrapper again.
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
    }
    /// A folder next to the notes that nobody can list: a note in it may use any attachment.
    private func hideAFolder(_ fx: LinkFixture) throws -> URL {
        let hidden = URL(fileURLWithPath: fx.env.path("Hidden"))
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: hidden.path)
        return hidden
    }

    @Test func nothingGoesAlongWhenAFolderCannotBeRead() async throws {
        let (fx, _, refactor) = try fixture(
            locked: ["Inbox/Secret.md": "![a](attachments/mine.png)\n"],
            protected: ["Inbox/attachments/mine.png": "PNG"])
        try await fx.sync()
        let hidden = try hideAFolder(fx)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hidden.path) }
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
        #expect(plan.warnings.contains { $0.kind == .attachmentNotMoved })
    }

    @Test func nothingGoesAlongWithAReadableNoteWhenAFolderCannotBeRead() async throws {
        let fx = try LinkFixture(
            files: ["Inbox/Plain.md": "![a](attachments/mine.png)\n"], binary: ["Inbox/attachments/mine.png"])
        try await fx.sync()
        let hidden = try hideAFolder(fx)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hidden.path) }
        let plan = try await fx.refactor.planMove(from: "Inbox/Plain.md", to: "Archive/Plain.md")
        #expect(plan.moves.map(\.to) == ["Archive/Plain.md"])
        #expect(plan.warnings.contains { $0.kind == .attachmentNotMoved })
    }
    @Test func anUnreadableReadableDiagramFileKeepsEveryAttachmentWhereItIs() async throws {
        let (fx, _, refactor) = try fixture(
            files: ["Inbox/attachments/wrapper.puml": "@startuml\n!include common.puml\n@enduml\n"],
            locked: ["Inbox/Secret.md": "![c](attachments/common.puml)\n"],
            protected: ["Inbox/attachments/common.puml": "@startuml"])
        try await fx.sync()
        // The wrapper cannot be read now (a file still being synchronized): what it includes is not known.
        let wrapper = fx.env.path("Inbox/attachments/wrapper.puml")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: wrapper)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: wrapper) }
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
        #expect(plan.warnings.contains { $0.kind == .attachmentNotMoved })
    }
    @Test func anAttachmentWithALinkThePlanCannotRewriteStaysAndTheNoteIsWarned() async throws {
        let (fx, _, refactor) = try fixture(
            locked: ["Inbox/Secret.md": "![photo](\nassets/photo.png)\n"],
            protected: ["Inbox/assets/photo.png": "PNG"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        // The link over two lines is not rewritten, so the file must not move out from under it.
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
        #expect(plan.warnings.contains { $0.kind == .attachmentNotMoved && $0.path == "Inbox/assets/photo.png" })
        #expect(plan.warnings.contains { $0.kind == .cannotKeepLink && $0.path == "Inbox/Secret.md" })
    }

    @Test(arguments: [false, true])
    func aDiagramFileThatIncludesAnotherStaysWhereItIs(protectedWrapper: Bool) async throws {
        let wrapper = "@startuml\n!include common.puml\n@enduml\n"
        let (fx, _, refactor) = try fixture(
            files: protectedWrapper ? [:] : ["Inbox/attachments/wrapper.puml": wrapper],
            locked: ["Inbox/Secret.md": "![d](attachments/wrapper.puml)\n"],
            protected: protectedWrapper
                ? ["Inbox/attachments/wrapper.puml": wrapper, "Inbox/attachments/common.puml": "@startuml"]
                : ["Inbox/attachments/common.puml": "@startuml"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        // Its include is relative and not rewritten: neither the wrapper nor what it includes goes anywhere.
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
        #expect(
            plan.warnings.contains { $0.kind == .attachmentNotMoved && $0.path == "Inbox/attachments/wrapper.puml" })
    }

    @Test func nothingGoesAlongWhenSomethingTypedIsNotSaved() async throws {
        let (fx, _, refactor) = try fixture(
            locked: ["Inbox/Secret.md": "![a](attachments/mine.png)\n"],
            protected: ["Inbox/attachments/mine.png": "PNG"])
        try await fx.sync()
        let plan = try await refactor.planMove(
            from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock", attachmentsMayMove: false)
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
        #expect(plan.warnings.contains { $0.kind == .attachmentNotMoved })
    }
}
// swiftlint:enable large_tuple
