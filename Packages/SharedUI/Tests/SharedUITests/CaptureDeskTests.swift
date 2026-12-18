import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor @Suite struct CaptureDeskTests {
    private func text(_ folder: TempFolder, _ path: String) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }

    // MARK: End of text

    @Test func endOfTextIsWhereTypingContinues() {
        #expect(CaptureDesk.endOfText("") == (0, 0))
        #expect(CaptureDesk.endOfText("one") == (0, 3))
        #expect(CaptureDesk.endOfText("one\ntwo") == (1, 3))
        // After a final line break the cursor is on the empty line below.
        #expect(CaptureDesk.endOfText("one\n") == (1, 0))
        #expect(CaptureDesk.endOfText("a\n\n") == (2, 0))
        // Columns count UTF-16 units, as the editor does.
        #expect(CaptureDesk.endOfText("😀") == (0, 2))
    }

    // MARK: Stats

    @Test func statsOfEmptyAndSimpleTexts() {
        #expect(CaptureDesk.stats(of: "") == .init(lines: 0, words: 0, characters: 0))
        #expect(CaptureDesk.stats(of: "one") == .init(lines: 1, words: 1, characters: 3))
        #expect(CaptureDesk.stats(of: "a b\nc\n") == .init(lines: 2, words: 3, characters: 6))
        #expect(CaptureDesk.stats(of: "a\n\n\nb") == .init(lines: 4, words: 2, characters: 5))
        #expect(CaptureDesk.stats(of: "  \n").words == 0)
    }

    @Test func statsCountCharactersNotBytes() {
        #expect(CaptureDesk.stats(of: "čau 👍").characters == 5)
    }

    // MARK: Settings

    @Test func theIconIsOnByDefaultAndTheAppStaysOpenOnlyWithIt() throws {
        let defaults = try #require(UserDefaults(suiteName: "CaptureDeskTests-\(UUID().uuidString)"))
        #expect(CaptureDesk.isIconEnabled(defaults))
        defaults.set(false, forKey: CaptureDesk.iconEnabledKey)
        #expect(!CaptureDesk.isIconEnabled(defaults))
        #expect(CaptureDesk.quitsAfterLastWindowClosed(iconEnabled: false))
        #expect(!CaptureDesk.quitsAfterLastWindowClosed(iconEnabled: true))
    }

    // MARK: Menu

    private let one = CaptureDesk.VaultChoice(id: UUID(), name: "One", isCurrent: true)
    private let two = CaptureDesk.VaultChoice(id: UUID(), name: "Two", isCurrent: false)

    private func titles(_ entries: [CaptureDesk.MenuEntry]) -> [CaptureDesk.MenuTitle?] {
        entries.map {
            switch $0 {
            case .action(_, let title, _), .submenu(let title, _): title
            case .separator: nil
            }
        }
    }

    @Test func menuHasTheEntriesOfTheIssueInOrder() {
        let entries = CaptureDesk.menu(vaults: [one], recents: [])
        #expect(
            titles(entries) == [
                .newNote, .addTask, .openToday, .recentNotes, .search, nil, .openApp, .settings, nil, .quit,
            ])
    }

    @Test func vaultSubmenuOnlyWithMoreVaultsAndTheCurrentOneIsDisabled() {
        #expect(!titles(CaptureDesk.menu(vaults: [one], recents: [])).contains(.vault))
        let entries = CaptureDesk.menu(vaults: [one, two], recents: [])
        #expect(titles(entries).contains(.vault))
        guard case .submenu(_, let choices)? = entries.first(where: { titles([$0]) == [.vault] }) else {
            Issue.record("no vault submenu")
            return
        }
        #expect(
            choices == [
                .action(.chooseVault(id: one.id), title: .literal("One"), isEnabled: false),
                .action(.chooseVault(id: two.id), title: .literal("Two"), isEnabled: true),
            ])
    }

    @Test func recentNotesAreCappedAtFive() {
        let recents = (1...8).map { CaptureDesk.RecentNote(path: "n\($0).md", title: "N\($0)") }
        let entries = CaptureDesk.menu(vaults: [one], recents: recents)
        guard case .submenu(_, let listed)? = entries.first(where: { titles([$0]) == [.recentNotes] }) else {
            Issue.record("no recent submenu")
            return
        }
        #expect(listed.count == 5)
        #expect(listed.first == .action(.openRecent(path: "n1.md"), title: .literal("N1"), isEnabled: true))
    }

    @Test func withoutAVaultTheNoteEntriesAreDisabled() {
        let entries = CaptureDesk.menu(vaults: [], recents: [], hasVault: false)
        for case .action(let action, _, let isEnabled) in entries {
            switch action {
            case .newNote, .addTask, .openToday, .search: #expect(!isEnabled)
            default: #expect(isEnabled)
            }
        }
    }

    @Test func windowsAreMatchedByVaultIDNotByName() {
        // Two vaults with the same name: `one` and `two` have the same name in the tests above.
        let other = UUID()
        #expect(CaptureDesk.windowIndex(forVault: two.id, among: [nil, one.id, two.id]) == 2)
        #expect(CaptureDesk.windowIndex(forVault: other, among: [one.id, nil]) == nil)
    }

    @Test func aChosenVaultIsNeverReplacedByAnotherOne() {
        let other = UUID()
        let windows: [UUID?] = [nil, one.id]
        // Open in a window: that window, whichever one is active.
        #expect(
            CaptureDesk.deskSource(
                chosenVault: one.id, windowVaults: windows, activeWindow: 0, standaloneVault: two.id) == .window(1))
        // Not in a window: the session of the icon, only when it has exactly that vault.
        #expect(
            CaptureDesk.deskSource(
                chosenVault: two.id, windowVaults: windows, activeWindow: 1, standaloneVault: two.id) == .standalone)
        #expect(
            CaptureDesk.deskSource(
                chosenVault: two.id, windowVaults: windows, activeWindow: 1, standaloneVault: other) == .none)
        #expect(
            CaptureDesk.deskSource(chosenVault: two.id, windowVaults: [], activeWindow: nil, standaloneVault: nil)
                == .none)
    }

    @Test func withoutAChoiceTheDeskFollowsTheActiveWindow() {
        #expect(
            CaptureDesk.deskSource(
                chosenVault: nil, windowVaults: [one.id, two.id], activeWindow: 1, standaloneVault: one.id)
                == .window(1))
        // The active window has no vault (or there is none): the session of the icon.
        #expect(
            CaptureDesk.deskSource(
                chosenVault: nil, windowVaults: [nil], activeWindow: 0, standaloneVault: one.id) == .standalone)
        #expect(
            CaptureDesk.deskSource(chosenVault: nil, windowVaults: [], activeWindow: nil, standaloneVault: nil)
                == .none)
    }

    // MARK: Target and creation

    @Test func targetIsCaptureInTheFolderWithTheInboxRoleElseInbox() async throws {
        let folder = try TempFolder()
        try folder.write("Quick/x.md")
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(session.captureDeskPath == "Inbox/Capture.md")
        try session.vault.setFolderRole(.inbox, to: "Quick")
        session.vault.refreshFolderRoles(replayingMoves: false)
        #expect(session.captureDeskPath == "Quick/Capture.md")
    }

    @Test func openingTheDeskWritesNothingAndTheFirstSaveCreatesTheFile() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let note = try await session.openCaptureDeskNote()
        #expect(note.path == "Inbox/Capture.md")
        #expect(note.text.isEmpty)
        #expect(!folder.exists("Inbox"))
        #expect(note.editor.applyTextChange(to: "first\n"))
        note.flushNow()
        #expect(try text(folder, "Inbox/Capture.md") == "first\n")
    }

    @Test func existingTextIsLoadedAndAppendedTo() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/Capture.md", "old\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let note = try await session.openCaptureDeskNote()
        #expect(note.text == "old\n")
        #expect(note.editor.applyTextChange(to: "old\nnew\n"))
        note.flushNow()
        #expect(try text(folder, "Inbox/Capture.md") == "old\nnew\n")
    }

    @Test func aFileChangedMeanwhileIsNotOverwritten() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/Capture.md", "old\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let note = try await session.openCaptureDeskNote()
        try folder.write("Inbox/Capture.md", "changed elsewhere\n")
        #expect(note.editor.applyTextChange(to: "old\nnew\n"))
        note.flushNow()
        #expect(try text(folder, "Inbox/Capture.md") == "changed elsewhere\n")
    }

    @Test func aLockedNoteIsNeverWrittenAsPlainText() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/Capture.md.n62lock", "locked")
        let session = try await makeSession(folder)
        defer { session.stop() }
        await #expect(throws: QuickCaptureError.locked) { try await session.openCaptureDeskNote() }
        #expect(!folder.exists("Inbox/Capture.md"))
    }
}
