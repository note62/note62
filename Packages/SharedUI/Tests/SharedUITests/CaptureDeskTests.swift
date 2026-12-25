import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor @Suite struct CaptureDeskTests {
    private let icon = CGRect(x: 1000, y: 876, width: 24, height: 24)

    @Test(arguments: [CGPoint(x: 1012, y: 888), CGPoint(x: 1000, y: 900)])
    func thePressOnTheIconThatClosedTheDeskDoesNotOpenItAgain(at location: CGPoint) {
        let press = CaptureDesk.Press(location: location, count: 7)

        #expect(CaptureDesk.closedByThisClick(press, count: 7, iconFrame: icon))
    }

    @Test func aClickOnTheIconAfterAPressElsewhereOrALaterClickOpensTheDesk() {
        let elsewhere = CaptureDesk.Press(location: CGPoint(x: 400, y: 300), count: 7)
        let onIcon = CaptureDesk.Press(location: CGPoint(x: 1012, y: 888), count: 7)

        #expect(!CaptureDesk.closedByThisClick(elsewhere, count: 8, iconFrame: icon))
        // Pressed on the icon and released outside of it: the next click is another one.
        #expect(!CaptureDesk.closedByThisClick(onIcon, count: 8, iconFrame: icon))
        #expect(!CaptureDesk.closedByThisClick(nil, count: 8, iconFrame: icon))
    }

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
        let scratch = TestDefaults("CaptureDeskTests")
        defer { scratch.cleanup() }
        let defaults = scratch.defaults
        #expect(CaptureDesk.isIconEnabled(defaults))
        defaults.set(false, forKey: CaptureDesk.iconEnabledKey)
        #expect(!CaptureDesk.isIconEnabled(defaults))
        #expect(CaptureDesk.quitsAfterLastWindowClosed(iconEnabled: false))
        #expect(!CaptureDesk.quitsAfterLastWindowClosed(iconEnabled: true))
    }

    // MARK: Menu

    private let one = UUID()
    private let two = UUID()

    private func titles(_ entries: [CaptureDesk.MenuEntry]) -> [CaptureDesk.MenuTitle?] {
        entries.map {
            switch $0 {
            case .action(_, let title, _), .submenu(let title, _): title
            case .separator: nil
            }
        }
    }

    @Test func menuHasTheEntriesOfTheIssueInOrder() {
        let entries = CaptureDesk.menu(recents: [])
        #expect(
            titles(entries) == [
                .newNote, .addTask, .openToday, .recentNotes, .search, nil, .openApp, .settings, nil, .quit,
            ])
    }

    @Test func menuHasNoVaultSubmenu() {
        let entries = CaptureDesk.menu(recents: [])
        #expect(entries.allSatisfy { if case .submenu(let title, _) = $0 { title == .recentNotes } else { true } })
    }

    @Test func recentNotesAreCappedAtFive() {
        let recents = (1...8).map { CaptureDesk.RecentNote(path: "n\($0).md", title: "N\($0)") }
        let entries = CaptureDesk.menu(recents: recents)
        guard case .submenu(_, let listed)? = entries.first(where: { titles([$0]) == [.recentNotes] }) else {
            Issue.record("no recent submenu")
            return
        }
        #expect(listed.count == 5)
        #expect(listed.first == .action(.openRecent(path: "n1.md"), title: .literal("N1"), isEnabled: true))
    }

    @Test func withoutAVaultTheNoteEntriesAreDisabled() {
        let entries = CaptureDesk.menu(recents: [], hasVault: false)
        for case .action(let action, _, let isEnabled) in entries {
            switch action {
            case .newNote, .addTask, .openToday, .search: #expect(!isEnabled)
            default: #expect(isEnabled)
            }
        }
    }

    @Test func windowsAreMatchedByVaultIDNotByName() {
        // Windows are told apart by the ID of their vault.
        let other = UUID()
        #expect(CaptureDesk.windowIndex(forVault: two, among: [nil, one, two]) == 2)
        #expect(CaptureDesk.windowIndex(forVault: other, among: [one, nil]) == nil)
    }

    @Test func theDeskFollowsTheActiveWindow() {
        #expect(
            CaptureDesk.deskSource(windowVaults: [one, two], activeWindow: 1, standaloneVault: one)
                == .window(1))
        // The active window has no vault (or there is none): the session of the icon.
        #expect(CaptureDesk.deskSource(windowVaults: [nil], activeWindow: 0, standaloneVault: one) == .standalone)
        #expect(CaptureDesk.deskSource(windowVaults: [], activeWindow: nil, standaloneVault: nil) == .none)
    }

    @Test func theSessionOfTheIconIsDroppedWhenAnotherVaultWasOpenedLast() {
        // Vault one without windows, then vault two in a window that is closed again, then no window.
        #expect(CaptureDesk.isStale(standaloneVault: one, lastVault: two))
        let staleDropped = CaptureDesk.isStale(standaloneVault: one, lastVault: two) ? nil : one
        #expect(CaptureDesk.deskSource(windowVaults: [], activeWindow: nil, standaloneVault: staleDropped) == .none)
        #expect(!CaptureDesk.isStale(standaloneVault: one, lastVault: one))
        #expect(!CaptureDesk.isStale(standaloneVault: one, lastVault: nil))
        #expect(!CaptureDesk.isStale(standaloneVault: nil, lastVault: two))
    }

    @Test func aNoteOpensInTheActiveWindowOfTheVaultNotInTheFirstOne() {
        // Two windows of the same vault: the one the user works in gets the note.
        #expect(CaptureDesk.windowIndex(forVault: one, among: [one, one], activeWindow: 1) == 1)
        // The active window shows another vault: the first window that has this one.
        #expect(CaptureDesk.windowIndex(forVault: one, among: [two, one, one], activeWindow: 0) == 1)
        #expect(CaptureDesk.windowIndex(forVault: one, among: [two], activeWindow: 0) == nil)
    }

    // MARK: Target and creation

    @Test func targetIsCaptureInTheFolderWithTheInboxRoleElseInbox() async throws {
        let folder = try TempFolder()
        try folder.write("Quick/x.md")
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(session.captureDeskPath == "Inbox/" + CaptureDesk.defaultNoteName())
        try session.vault.setFolderRole(.inbox, to: "Quick")
        session.vault.refreshFolderRoles(replayingMoves: false)
        #expect(session.captureDeskPath == "Quick/" + CaptureDesk.defaultNoteName())
    }

    @Test func openingTheDeskWritesNothingAndTheFirstSaveCreatesTheFile() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let note = try await session.openCaptureDeskNote()
        #expect(note.path == "Inbox/" + CaptureDesk.defaultNoteName())
        #expect(note.text.isEmpty)
        #expect(!folder.exists("Inbox"))
        #expect(note.editor.applyTextChange(to: "first\n"))
        note.flushNow()
        #expect(try withoutNewID(text(folder, "Inbox/" + CaptureDesk.defaultNoteName())) == "first\n")
    }

    // MARK: The note as a role of the vault (#846)

    @Test func theDefaultNameFollowsTheLanguageOfTheApp() {
        #expect(CaptureDesk.defaultNoteName(localization: "cs") == "Zápisník.md")
        #expect(CaptureDesk.defaultNoteName(localization: "en") == "Scratchpad.md")
        #expect(CaptureDesk.defaultNoteName(localization: "de") == "Scratchpad.md")
    }

    @Test func anOldCaptureNoteIsJustANoteAndTheQuickNoteIsNew() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/Capture.md", "old\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(session.vault.loadQuickNote() == nil)
        #expect(try await session.deskNotePath(for: .capture) == defaultDeskNote)
        #expect(session.captureDeskPath == defaultDeskNote)
        // The role is made on first use; Capture.md is left alone.
        #expect(session.vault.loadQuickNote() == defaultDeskNote)
        #expect(try text(folder, "Inbox/Capture.md") == "old\n")
    }

    @Test func aStoredRoleHoldsEvenWhenAnOldCaptureNoteExists() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/Capture.md", "old\n")
        try folder.write("Inbox/Moje.md", "mine\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        try session.vault.setQuickNote("Inbox/Moje.md")
        #expect(session.captureDeskPath == "Inbox/Moje.md")
        #expect(try await session.deskNotePath(for: .capture) == "Inbox/Moje.md")
    }

    @Test func theImplicitNoteIsStoredBeforeItIsRenamed() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(session.adoptedQuickNotePath() == defaultDeskNote)
        try folder.write(defaultDeskNote, "x\n")
        await session.openAfterRefresh(defaultDeskNote)
        try session.vault.move(from: defaultDeskNote, to: "Inbox/Moje.md")
        #expect(session.captureDeskPath == "Inbox/Moje.md")
    }

    @Test func aLockedQuickNoteIsFoundInTheTreeByItsFile() async throws {
        let folder = try TempFolder()
        try folder.write("Areas/Ideas.md.n62lock", "locked")
        try folder.write("Areas/Plain.md", "plain\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(session.quickNoteTreePath("Areas/Ideas.md") == "Areas/Ideas.md.n62lock")
        #expect(session.quickNoteTreePath("Areas/Plain.md") == "Areas/Plain.md")
        #expect(session.quickNoteTreePath("Areas/Gone.md") == nil)
        // The rename of the file of a locked note keeps the role, which names the logical path.
        try session.vault.setQuickNote("Areas/Ideas.md.n62lock")
        try session.vault.move(from: "Areas/Ideas.md.n62lock", to: "Areas/Moje.md.n62lock")
        #expect(session.vault.loadQuickNote() == "Areas/Moje.md")
    }

    @Test func theQuickNoteCanOnlyBeChosenFromNotes() async throws {
        let folder = try TempFolder()
        try folder.write("Areas/Ideas.md", "ideas\n")
        try folder.write("Areas/Locked.md.n62lock", "locked")
        try folder.write("Data/config.json", "{}")
        try folder.write("Data/config.yaml", "a: 1\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let all = await session.quickOpenCandidates().map(\.path)
        #expect(all.contains("Data/config.json"))
        let paths = await session.quickNoteCandidates().map(\.path)
        #expect(paths.contains("Areas/Ideas.md"))
        #expect(!paths.contains { $0.hasSuffix(".json") || $0.hasSuffix(".yaml") })
    }

    @Test func aNewNoteGetsTheNameOnceAndKeepsItAfterwards() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let first = try await session.deskNotePath(for: .capture)
        #expect(first == "Inbox/" + CaptureDesk.defaultNoteName())
        // Another device (another language) has chosen the name already: this one follows it.
        try session.vault.setQuickNote("Inbox/Zápisník.md")
        #expect(try await session.deskNotePath(for: .capture) == "Inbox/Zápisník.md")
        #expect(!folder.exists("Inbox"))
    }

    @Test func anotherNoteOfTheVaultCanBeChosen() async throws {
        let folder = try TempFolder()
        try folder.write("Areas/Ideas.md", "ideas\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(session.setQuickNote("Areas/Ideas.md"))
        let note = try await session.openCaptureDeskNote()
        #expect(note.path == "Areas/Ideas.md")
        #expect(note.text == "ideas\n")
        #expect(!session.setQuickNote("../outside.md"))
    }

    @Test func existingTextIsLoadedAndAppendedTo() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote, "old\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let note = try await session.openCaptureDeskNote()
        #expect(note.text == "old\n")
        #expect(note.editor.applyTextChange(to: "old\nnew\n"))
        note.flushNow()
        #expect(try text(folder, defaultDeskNote) == "old\nnew\n")
    }

    @Test func aFileChangedMeanwhileIsNotOverwritten() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote, "old\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let note = try await session.openCaptureDeskNote()
        try folder.write(defaultDeskNote, "changed elsewhere\n")
        #expect(note.editor.applyTextChange(to: "old\nnew\n"))
        note.flushNow()
        #expect(try text(folder, defaultDeskNote) == "changed elsewhere\n")
    }

    @Test func aLockedNoteIsNeverWrittenAsPlainText() async throws {
        let folder = try TempFolder()
        try folder.write(defaultDeskNote + ".n62lock", "locked")
        let session = try await makeSession(folder)
        defer { session.stop() }
        await #expect(throws: QuickCaptureError.locked) { try await session.openCaptureDeskNote() }
        #expect(!folder.exists(defaultDeskNote))
    }
}
