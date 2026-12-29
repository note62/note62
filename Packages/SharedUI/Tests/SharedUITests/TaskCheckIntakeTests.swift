import Foundation
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

private let id = "3c8f2b61-7a1d-4c55-9f0e-2d9b6a4e1c70"

/// A vault with `A.md`, its session and a mailbox; `check` leaves the record a widget would have left.
@MainActor
private struct Setup {
    let vault: TempFolder
    let group: TempFolder
    let session: VaultSession
    let mailbox: TaskCheckMailbox
    let intake: TaskCheckIntake

    init(_ text: String) async throws {
        vault = try TempFolder()
        group = try TempFolder()
        try vault.write("A.md", text)
        session = try await makeIndexedSession(vault)
        mailbox = TaskCheckMailbox(directory: group.url.appending(path: TaskCheck.folderName))
        intake = TaskCheckIntake(mailbox: mailbox)
    }

    func check(_ source: String, line: Int, path: String = "A.md", note: String? = nil, vaultID: UUID? = nil) throws {
        try mailbox.submit(
            TaskCheck(
                vaultID: vaultID ?? session.vault.id, path: path, note: note, line: line, source: source,
                tapped: Date()))
    }

    func text(_ path: String = "A.md") throws -> String {
        try String(contentsOf: vault.url.appending(path: path), encoding: .utf8)
    }
}

/// Every row of the table of conflicts of ADR 0013.
@MainActor
@Suite struct TaskCheckIntakeTests {
    @Test func aCheckIsWrittenAndItsRecordDeleted() async throws {
        let setup = try await Setup("- [ ] call @2026-12-11\n- [@] mail\n")
        defer { setup.session.stop() }
        try setup.check("- [ ] call @2026-12-11", line: 0)
        try setup.check("- [@] mail", line: 1)
        let result = await setup.intake.drain(into: setup.session)
        #expect(result.written == 2)
        #expect(try setup.text().hasPrefix("- [x] call @2026-12-11 done:"))
        #expect(try setup.text().contains("- [x] mail"))
        #expect(setup.mailbox.pending().isEmpty)
    }

    @Test func theOpenNoteWithUnsavedTextGetsOneUndoableEdit() async throws {
        let setup = try await Setup("- [ ] call\n")
        defer { setup.session.stop() }
        setup.session.open("A.md")
        #expect(await eventually { setup.session.openNote != nil })
        let open = try #require(setup.session.openNote)
        open.editor.applyTextChange(to: open.editor.text + "typed\n")
        try setup.check("- [ ] call", line: 0)
        #expect(await setup.intake.drain(into: setup.session).written == 1)
        #expect(open.editor.text.contains("- [x] call"))
        #expect(open.editor.text.contains("typed"))
        #expect(try setup.text().contains("typed"))
        #expect(setup.mailbox.pending().isEmpty)
    }

    @Test func aMovedLineIsFoundByItsTextOrBlockID() async throws {
        let setup = try await Setup("new line\n\n- [ ] call\n- [ ] write the long report ^r1\n")
        defer { setup.session.stop() }
        try setup.check("- [ ] call", line: 0)
        try setup.check("- [ ] write the report ^r1", line: 1)
        #expect(await setup.intake.drain(into: setup.session).written == 2)
        #expect(try setup.text().contains("- [x] call"))
        #expect(try setup.text().contains("- [x] write the long report"))
    }

    /// Two identical lines without block IDs: a repeated check must not move on to the twin.
    @Test(arguments: [0, 1]) func theSameCheckTwiceCompletesOneOfTwoIdenticalLines(line: Int) async throws {
        let setup = try await Setup("- [ ] call\n- [ ] call\n")
        defer { setup.session.stop() }
        try setup.check("- [ ] call", line: line)
        try setup.check("- [ ] call", line: line)
        let result = await setup.intake.drain(into: setup.session)
        #expect(result.written == 1)
        #expect(result.refused.isEmpty)
        #expect(try setup.text().components(separatedBy: "- [ ] call").count == 2)
        #expect(setup.mailbox.pending().isEmpty)
    }

    @Test func aRecordThatCouldNotBeDeletedDoesNotCompleteTheTwin() async throws {
        let setup = try await Setup("- [ ] call\n- [ ] call\n")
        defer { setup.session.stop() }
        try setup.check("- [ ] call", line: 0)
        let folder = setup.mailbox.directory.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        let first = await setup.intake.drain(into: setup.session)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        #expect(first.written == 1)
        #expect(setup.mailbox.pending().count == 1)
        #expect(await setup.intake.drain(into: setup.session).written == 0)
        #expect(try setup.text().components(separatedBy: "- [ ] call").count == 2)
        #expect(setup.mailbox.pending().isEmpty)
    }

    @Test(arguments: [[0, 1], [1, 0]]) func checksOfBothIdenticalLinesCompleteBoth(lines: [Int]) async throws {
        let setup = try await Setup("- [ ] call\n- [ ] call\n")
        defer { setup.session.stop() }
        for line in lines { try setup.check("- [ ] call", line: line) }
        #expect(await setup.intake.drain(into: setup.session).written == 2)
        #expect(!(try setup.text().contains("- [ ] call")))
    }

    /// Completing a repeating task adds a line: where that leaves a doubt, nothing more is written and it is said.
    @Test(arguments: [[0, 0], [1, 1], [0, 1], [1, 0]])
    func twoChecksOfIdenticalRepeatingTasksNeverTakeAWrongLine(lines: [Int]) async throws {
        let source = "- [ ] water @2026-12-11 every day"
        let setup = try await Setup(source + "\n" + source + "\n")
        defer { setup.session.stop() }
        for line in lines { try setup.check(source, line: line) }
        let result = await setup.intake.drain(into: setup.session)
        let done = try setup.text().components(separatedBy: "- [x] water").count - 1
        #expect(done == result.written)
        if lines[0] == lines[1] { #expect(done == 1) }
        #expect(done + result.refused.count == 2 || (done == 1 && lines[0] == lines[1]))
    }

    @Test func anAmbiguousOrGoneLineIsNotWritten() async throws {
        let text = "intro\n- [ ] twice\n- [ ] twice\n"
        let setup = try await Setup(text)
        defer { setup.session.stop() }
        try setup.check("- [ ] twice", line: 0)
        try setup.check("- [ ] gone", line: 1)
        try setup.check("- [ ] elsewhere", line: 0, path: "Missing.md")
        let result = await setup.intake.drain(into: setup.session)
        #expect(result.refused == [.changed, .changed, .changed])
        #expect(try setup.text() == text)
        #expect(setup.mailbox.pending().isEmpty)
    }

    @Test func theSameCheckTwiceWritesOnce() async throws {
        let setup = try await Setup("- [ ] call\n")
        defer { setup.session.stop() }
        try setup.check("- [ ] call", line: 0)
        try setup.check("- [ ] call", line: 0)
        let result = await setup.intake.drain(into: setup.session)
        #expect(result.written == 1)
        #expect(result.refused.isEmpty)
        let once = try setup.text()
        // A later tap on a widget that was not redrawn yet: the task never turns back.
        try setup.check("- [ ] call", line: 0)
        #expect(await setup.intake.drain(into: setup.session).written == 0)
        #expect(try setup.text() == once)
    }

    @Test(arguments: ["", " ^p1"]) func aRepeatingTaskCheckedTwiceHasOneNextOccurrence(block: String) async throws {
        let line = "- [ ] water @2026-12-11 every day" + block
        let setup = try await Setup(line + "\n")
        defer { setup.session.stop() }
        try setup.check(line, line: 0)
        try setup.check(line, line: 0)
        #expect(await setup.intake.drain(into: setup.session).written == 1)
        let tasks = TaskItem.parseAll(in: try setup.text())
        #expect(tasks.filter { $0.state == .done }.count == 1)
        #expect(tasks.filter { $0.state == .open }.count == 1)
    }

    @Test func aChangeFromOutsideIsReadBeforeWriting() async throws {
        let setup = try await Setup("- [ ] call\n")
        defer { setup.session.stop() }
        try setup.check("- [ ] call", line: 0)
        // The sync writes before the index knows.
        try setup.vault.write("A.md", "from the other device\n- [ ] call\n")
        #expect(await setup.intake.drain(into: setup.session).written == 1)
        #expect(try setup.text().hasPrefix("from the other device\n- [x] call"))
    }

    @Test(arguments: ["twin", "content", "renamed"]) func aLockedNoteIsNeverWritten(form: String) async throws {
        let setup = try await Setup("---\nid: \(id)\n---\n- [ ] private\n")
        defer { setup.session.stop() }
        try setup.check("- [ ] private", line: 3, note: id)
        let locked = "N62LOCK 1\ncipher\n- [ ] private\n"
        let file = form == "content" ? "A.md" : (form == "twin" ? "A.md.n62lock" : "B.md.n62lock")
        if form != "content" { try FileManager.default.removeItem(at: setup.vault.url.appending(path: "A.md")) }
        try setup.vault.write(file, locked)
        let result = await setup.intake.drain(into: setup.session)
        #expect(result.written == 0)
        #expect(result.refused == [form == "renamed" ? .changed : .locked])
        #expect(try setup.text(file) == locked)
    }

    @Test func aRenamedNoteIsFoundByItsID() async throws {
        let text = "---\nid: \(id)\n---\n- [ ] call\n"
        let setup = try await Setup(text)
        setup.session.stop()
        try FileManager.default.moveItem(
            at: setup.vault.url.appending(path: "A.md"), to: setup.vault.url.appending(path: "B.md"))
        let session = try await makeIndexedSession(setup.vault)
        defer { session.stop() }
        try setup.check("- [ ] call", line: 3, note: id, vaultID: session.vault.id)
        #expect(await setup.intake.drain(into: session).written == 1)
        #expect(try setup.text("B.md").contains("- [x] call"))
    }

    @Test func aDoneTaskWithOtherTagsDoesNotStandForTheCheckedOne() async throws {
        let setup = try await Setup("intro\n- [x] call #home\n- [ ] call #work\n")
        defer { setup.session.stop() }
        try setup.check("- [ ] call #work", line: 0)
        #expect(await setup.intake.drain(into: setup.session).written == 1)
        #expect(try setup.text().contains("- [x] call #work"))
    }

    @Test func anotherNoteAtTheOldPathIsNotChecked() async throws {
        let setup = try await Setup("---\nid: \(id)\n---\n- [ ] call\n")
        setup.session.stop()
        try FileManager.default.moveItem(
            at: setup.vault.url.appending(path: "A.md"), to: setup.vault.url.appending(path: "B.md"))
        try setup.vault.write("A.md", "---\nid: another\n---\n- [ ] call\n")
        let session = try await makeIndexedSession(setup.vault)
        defer { session.stop() }
        try setup.check("- [ ] call", line: 3, note: id, vaultID: session.vault.id)
        #expect(await setup.intake.drain(into: session).written == 1)
        #expect(try setup.text("B.md").contains("- [x] call"))
        #expect(try setup.text().contains("- [ ] call"))
    }

    /// The other note at the old path is not downloaded: nothing waits for it.
    @Test func aMovedNoteIsCheckedWhileTheOneAtItsOldPathIsAway() async throws {
        let setup = try await Setup("---\nid: \(id)\n---\n- [ ] call\n")
        setup.session.stop()
        try FileManager.default.moveItem(
            at: setup.vault.url.appending(path: "A.md"), to: setup.vault.url.appending(path: "B.md"))
        try Data().write(to: setup.vault.url.appending(path: CloudPlaceholder.name(for: "A.md")))
        let session = try await makeIndexedSession(setup.vault)
        defer { session.stop() }
        try setup.check("- [ ] call", line: 3, note: id, vaultID: session.vault.id)
        let result = await setup.intake.drain(into: session)
        #expect(result.written == 1 && !result.awaitsDownload)
        #expect(try setup.text("B.md").contains("- [x] call"))
    }

    @Test func aRunAskedForDuringAnotherIsNotDropped() async throws {
        let first = try await Setup("- [ ] other\n")
        let second = try await Setup("- [ ] call\n")
        defer {
            first.session.stop()
            second.session.stop()
        }
        try first.check("- [ ] call", line: 0, vaultID: second.session.vault.id)
        let indexing = VaultSession(
            vault: try Vault.open(at: first.vault.url), watcherBackend: .polling(interval: 0.1),
            indexLocation: .directory(first.vault.url.deletingLastPathComponent().appending(path: "i-\(UUID())")),
            recentsStore: nil, dayNotifications: NotificationCenter())
        defer { indexing.stop() }
        await indexing.start()
        let one = Task { @MainActor in await first.intake.drain(into: indexing) }
        let two = Task { @MainActor in await first.intake.drain(into: second.session) }
        _ = await one.value
        #expect(await two.value.written == 1)
        #expect(try second.text().contains("- [x] call"))
    }

    @Test(arguments: ["---\nid: 9b2f6c1e-0000-4000-8000-000000000001\n---\n", ""])
    func aNoteThatCannotBeReadKeepsItsCheck(head: String) async throws {
        let note = head.isEmpty ? nil : "9b2f6c1e-0000-4000-8000-000000000001"
        let setup = try await Setup(head + "- [ ] call\n")
        defer { setup.session.stop() }
        try setup.check("- [ ] call", line: head.isEmpty ? 0 : 3, note: note)
        let path = setup.vault.url.appending(path: "A.md").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        let blocked = await setup.intake.drain(into: setup.session)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        #expect(blocked.refused.isEmpty)
        #expect(blocked.kept == 1)
        #expect(await setup.intake.drain(into: setup.session).written == 1)
    }

    @Test func aRunThatFindsItsRecordTakenReturnsAfterTheSending() async throws {
        let setup = try await Setup("- [ ] call\n")
        defer { setup.session.stop() }
        var events: [String] = []
        let intake = TaskCheckIntake(mailbox: setup.mailbox) { _ in
            try? await Task.sleep(for: .milliseconds(100))
            events.append("sent")
        }
        try setup.check("- [ ] call", line: 0)
        let first = Task { @MainActor in await intake.drain(into: setup.session) }
        let second = Task { @MainActor in
            #expect(await intake.drain(into: setup.session).written == 0)
            events.append("returned")
        }
        #expect(await first.value.written == 1)
        await second.value
        #expect(events == ["sent", "returned"])
    }

    @Test func aCancelledTaskStaysAndAnotherVaultWaits() async throws {
        let setup = try await Setup("- [-] dropped\n- [ ] call\n")
        defer { setup.session.stop() }
        try setup.check("- [ ] dropped", line: 0)
        try setup.check("- [ ] call", line: 1, vaultID: UUID())
        try Data("nonsense".utf8).write(to: setup.mailbox.directory.appending(path: "bad.json"))
        let result = await setup.intake.drain(into: setup.session)
        #expect(result.written == 0)
        #expect(result.kept == 1)
        #expect(try setup.text() == "- [-] dropped\n- [ ] call\n")
        #expect(setup.mailbox.pending().count == 1)
        #expect(
            FileManager.default.fileExists(atPath: setup.mailbox.directory.appending(path: "rejected/bad.json").path))
    }

    @Test func theRecordOfTheSnapshotChecksItsTask() async throws {
        let setup = try await Setup("# Plan\n\n- [ ] call @2026-12-11\n")
        defer { setup.session.stop() }
        let writer = WidgetSnapshotWriter(
            folder: setup.group.url,
            colors: {
                let palette = WidgetSnapshot.Colors(ThemePalette.fallback)
                return (palette, palette)
            }, reload: {})
        await writer.update(session: setup.session)
        let snapshot = try #require(WidgetSnapshot.read(in: setup.group.url))
        let item = try #require(snapshot.items.first)
        // The widget showed another vault, or the line before an edit: its tap leaves nothing.
        #expect(snapshot.check(of: item.id, vault: UUID(), source: item.source) == nil)
        #expect(snapshot.check(of: item.id, vault: snapshot.vaultID, source: "- [ ] call @2026-12-01") == nil)
        let check = try #require(snapshot.check(of: item.id, vault: snapshot.vaultID, source: item.source))
        try setup.mailbox.submit(check)
        #expect(snapshot.waiting([check]) == [snapshot.items[0].id])
        #expect(await setup.intake.drain(into: setup.session).written == 1)
    }
}
