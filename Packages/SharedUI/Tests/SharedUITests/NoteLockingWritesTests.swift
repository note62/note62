import Foundation
import Testing
import VaultKit
import ViewsKit

@testable import SharedUI

/// Docs/16: the vault, not the window, refuses every write to a note that is being locked, so a window that did not
/// start the locking (or a write that began before it) cannot bring back a plain file.
@MainActor
@Suite struct NoteLockingWritesTests {
    private static let done = "- [ ] call @2026-12-11 14:30"

    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n")
        try folder.write("Diary.md", "# Diary\n\nWent to the garden today.\n")
        try folder.write("Work/Todo.md", "Todo [[Garden]]\n")
        try folder.write("P/Zahrada.md", "---\nstatus: active\n---\n# Zahrada\n")
        return folder
    }

    private func text(_ folder: TempFolder, _ path: String) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func aMentionIsNotLinkedInANoteBeingLockedInAnotherWindow() async throws {
        let folder = try vaultFolder()
        let first = try await makeIndexedSession(folder)
        let second = try await makeIndexedSession(folder)
        defer {
            first.stop()
            second.stop()
        }
        let mention = try #require(await first.backlinks(for: "Garden.md").unlinked.first { $0.path == "Diary.md" })
        // The other window marks the note; the vault value of this one is a different value on the same folder.
        second.vault.lockGate.begin(["Diary.md"])
        #expect(await first.link(mention, to: "Garden.md") == false)
        #expect(try text(folder, "Diary.md") == "# Diary\n\nWent to the garden today.\n")
        second.vault.lockGate.end(["Diary.md"])
        #expect(await first.link(mention, to: "Garden.md"))
    }

    @Test func aDiagramFileThatIsEncryptedWithTheNoteIsHeldLikeTheNoteAgainstOtherWindows() async throws {
        let folder = try vaultFolder()
        try folder.write("flow.puml", "@startuml\nA -> B\n@enduml\n")
        let first = try await makeIndexedSession(folder)
        let second = try await makeIndexedSession(folder)
        defer {
            first.stop()
            second.stop()
        }
        var plan = AttachmentProtectionPlan()
        plan.exclusive = ["flow.puml"]
        let held = first.holdExclusiveAttachments(of: plan, besides: ["Diary.md"])
        #expect(held == ["Diary.md", "flow.puml"])
        // The save of another window of the diagram file is refused, not lost between the check and the removal.
        #expect(throws: VaultError.noteBeingLocked("flow.puml")) {
            try second.vault.writeNote("changed\n", to: "flow.puml")
        }
        first.vault.lockGate.end(["flow.puml"])
        #expect(!second.vault.lockGate.isLocking("flow.puml"))
        try second.vault.writeNote("changed\n", to: "flow.puml")
    }

    @Test func aViewDoesNotWriteANoteBeingLockedEvenIfItDoesNotKnow() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        // `isBeingLocked` of the model says no (the check in front of the write is not what stops it).
        guard
            case .success(let definition) = ViewDefinition.parse(
                block: "type: table\nsource: folder:P\ncolumns: [title, status]")
        else { return }
        let model = ViewPanelModel(
            vault: session.vault, index: session.index, definition: definition, now: session.now)
        await model.reload()
        guard case .table(let table)? = model.result, let row = table.rows.first else {
            Issue.record("no table")
            return
        }
        session.vault.lockGate.begin(["P/Zahrada.md"])
        #expect(await model.setCell(row: row, column: "status", text: "done") == false)
        #expect(model.actionFailure as? ViewEditError == .noteBeingLocked(path: "P/Zahrada.md"))
        #expect(try text(folder, "P/Zahrada.md") == "---\nstatus: active\n---\n# Zahrada\n")
        session.vault.lockGate.end(["P/Zahrada.md"])
    }

    @Test func aTaskEditOfASessionIsRefusedWhenAnotherWindowIsLocking() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# Note\n" + Self.done + "\n")
        let first = try await makeIndexedSession(folder)
        let second = try await makeIndexedSession(folder)
        defer {
            first.stop()
            second.stop()
        }
        second.pathsBeingLocked.insert("A.md")
        #expect(first.pathsBeingLocked == ["A.md"])
        #expect(throws: ViewEditError.noteBeingLocked(path: "A.md")) {
            try first.editTask(inNote: "A.md", line: 1, source: Self.done, change: .setDue(nil))
        }
        #expect(try text(folder, "A.md") == "# Note\n" + Self.done + "\n")
    }

    @Test func aNotificationActionFindsNoPlainWriteWhenTheLockingBeganMeanwhile() async throws {
        let harness = try await Harness(["A.md": "# Note\n" + Self.done + "\n"])
        defer { harness.stop() }
        harness.service.attach(harness.session)
        // Another window locks the note: this window's own set is empty.
        let other = try Vault.open(at: harness.folder.url)
        other.lockGate.begin(["A.md"])
        let response = TaskNotificationResponse(
            kind: .action(.done), vaultID: harness.session.vault.id, taskID: "none", notePath: "A.md", line: 1,
            source: Self.done)
        await harness.service.perform(response, in: harness.session)
        #expect(try harness.read("A.md") == "# Note\n" + Self.done + "\n")
        #expect(harness.service.actionFailures.count == 1)
        other.lockGate.end(["A.md"])
    }

    @Test func aRewriteOfLinksIsRefusedForANoteThatAnotherWindowLocks() async throws {
        let folder = try vaultFolder()
        let first = try await makeIndexedSession(folder)
        let second = try await makeIndexedSession(folder)
        defer {
            first.stop()
            second.stop()
        }
        let preview = try await first.planRefactor(.rename(path: "Garden.md", name: "Orchard"))
        second.vault.lockGate.begin(["Work/Todo.md"])
        await #expect(throws: (any Error).self) { _ = try await first.applyRefactor(preview) }
        #expect(try text(folder, "Work/Todo.md") == "Todo [[Garden]]\n")
        second.vault.lockGate.end(["Work/Todo.md"])
    }
}
