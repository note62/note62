import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// What waits outside the vault under its old ID when it takes the ID of its server (#1008): the taps of the widgets,
/// what was shared to one of its folders, and the choices kept in the defaults.
@MainActor
@Suite struct VaultIDLeftoversTests {
    private let captured = Date(timeIntervalSince1970: 1_797_586_200)

    private func mailbox<Record: MailboxRecord>(_ group: TempFolder) -> RecordMailbox<Record> {
        RecordMailbox(directory: group.url.appending(path: Record.folderName))
    }

    /// The step of the journal and the cleanup of the old ID after it.
    private func adopt(_ old: UUID, as new: UUID, in group: TempFolder) throws {
        try SharedLeftovers.move(from: old, to: new, in: group.url)
        SharedLeftovers.remove(of: [old], remembered: [new], in: group.url)
    }

    @Test func aTapOfAWidgetIsWrittenIntoTheVaultWithItsNewID() async throws {
        let (folder, group) = (try TempFolder(), try TempFolder())
        try folder.write("A.md", "- [ ] call\n- [ ] mail\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let (old, other) = (UUID(), UUID())
        let checks: TaskCheckMailbox = mailbox(group)
        for (vault, line, source) in [(old, 0, "- [ ] call"), (other, 1, "- [ ] mail")] {
            try checks.submit(
                TaskCheck(vaultID: vault, path: "A.md", note: nil, line: line, source: source, tapped: captured))
        }
        try adopt(old, as: session.vault.id, in: group)
        #expect(await TaskCheckIntake(mailbox: checks).drain(into: session).written == 1)
        let text = try session.vault.readNote(at: "A.md")
        #expect(text.contains("- [x] call") && text.contains("- [ ] mail"))
        // The tap of another vault waits for it.
        #expect(try checks.pending().map { try checks.read($0).vaultID } == [other])
    }

    @Test func aFailedMoveDeletesNoTapAndCanRunAgain() throws {
        let group = try TempFolder()
        let (old, new) = (UUID(), UUID())
        let checks: TaskCheckMailbox = mailbox(group)
        let entry = try checks.submit(
            TaskCheck(vaultID: old, path: "Run.md", note: "n", line: 0, source: "", tapped: captured, day: "2026-12-29")
        )
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: checks.directory.path)
        #expect(throws: (any Error).self) { try SharedLeftovers.move(from: old, to: new, in: group.url) }
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: checks.directory.path)
        #expect(try checks.read(entry).vaultID == old)
        try adopt(old, as: new, in: group)
        #expect(checks.pending() == [entry])
        var expected = TaskCheck(
            vaultID: new, path: "Run.md", note: "n", line: 0, source: "", tapped: captured, day: "2026-12-29")
        expected.tapped = try checks.read(entry).tapped
        #expect(try checks.read(entry) == expected)
    }

    /// The folder counts only in the vault it was chosen from: under the old ID the note would go to the Inbox.
    @Test func whatWasSharedToAFolderStillGoesThere() async throws {
        let (folder, group) = (try TempFolder(), try TempFolder())
        try folder.write("Work/A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let (old, other) = (UUID(), UUID())
        let clips: ShareClipMailbox = mailbox(group)
        let vaults: [UUID?] = [old, other, nil]
        let entries = try vaults.map {
            try clips.submit(
                ShareClip(
                    title: "Shared", text: "text", place: $0 == nil ? .inbox : .folder("Work"), vault: $0,
                    captured: captured))
        }
        try adopt(old, as: session.vault.id, in: group)
        #expect(try entries.map { try clips.read($0).vault } == [session.vault.id, other, nil])
        let path = try await session.captureWebClip(clips.read(entries[0]), id: entries[0].id)
        #expect(path.hasPrefix("Work/"))
    }

    @Test func theJournalsOfferedInShortcutsStayOffered() {
        let (old, new, other) = (UUID(), UUID(), UUID())
        let defaults = TestDefaults().defaults
        IntentJournalStore.save(["Diary"], of: old, defaults)
        IntentJournalStore.save(["Trips"], of: other, defaults)
        for _ in 0..<2 {
            // Again (a crash after the step): nothing changes.
            VaultIDAdoptionSupport.renameDefaults(defaults, from: old, to: new)
            #expect(IntentJournalStore.journals(of: new, defaults) == ["Diary"])
            #expect(IntentJournalStore.journals(of: old, defaults).isEmpty)
            #expect(IntentJournalStore.journals(of: other, defaults) == ["Trips"])
        }
        // A value the new ID has already stays, as with the other settings.
        IntentJournalStore.save(["Late"], of: old, defaults)
        VaultIDAdoptionSupport.renameDefaults(defaults, from: old, to: new)
        #expect(IntentJournalStore.journals(of: new, defaults) == ["Diary"])
        #expect(IntentJournalStore.journals(of: old, defaults).isEmpty)
    }
}
