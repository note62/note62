import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// Moving items to the trash leaves the left panel where it is, whatever the middle column shows after that (#1754).
@MainActor
@Suite struct SidebarFollowTrashTests {
    /// The left panel of a window: it does what the window does when the content of the middle changes.
    @MainActor private final class Panel {
        let session: VaultSession
        var area: SidebarArea?
        /// The last click in the panel was long ago: the question before a folder goes to the trash took its time.
        var follow = SidebarFollow()
        private var seen: SidebarContentKey

        init(_ session: VaultSession, shows area: SidebarArea?) {
            self.session = session
            self.area = area
            seen = session.sidebarContentKey
            follow.panelUsed(at: Date(timeIntervalSinceNow: -5))
        }

        /// The window draws itself again. Returns whether the content changed.
        @discardableResult func update() -> Bool {
            guard session.sidebarContentKey != seen else { return false }
            seen = session.sidebarContentKey
            if let next = follow.areaAfterContentChange(in: session, current: area, at: Date()) { area = next }
            return true
        }
    }

    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Journal/Ideas.md", "# Ideas\n")
        try folder.write("Journal/Trips/Brno.md", "# Brno\n")
        try folder.write("Journals/2026-12-30.md", "A day.\n")
        try folder.write("Plans.md", "# Plans\n")
        try folder.write("Budget.md", "# Budget\n")
        try folder.write("Map.png", "picture")
        try JournalStore(vault: try Vault.open(at: folder.url)).save(JournalSettings(path: "Journals"))
        return folder
    }

    /// A window with the page of a journal in the first tab and `notes` in the next ones, the last one shown.
    private func session(_ folder: TempFolder, notes: String...) async throws -> VaultSession {
        let session = VaultSession(
            vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 0.1),
            autosaveDelay: .milliseconds(60), dayNotifications: NotificationCenter())
        await session.start()
        session.showJournal(atPath: "Journals")
        for note in notes {
            session.open(note, inNewTab: true)
            #expect(await eventually { session.openNote?.path == note })
        }
        return session
    }

    @Test func aTrashedFolderWithTheOpenNoteKeepsThePanelAndTheUndoToo() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder, notes: "Journal/Ideas.md")
        defer { session.stop() }
        let panel = Panel(session, shows: .files)

        try await session.moveToTrash("Journal")
        #expect(panel.update())
        #expect(session.activeContent == .journal, "the neighboring tab")
        #expect(panel.area == .files)

        try await session.restoreLastTrashed()
        panel.update()
        #expect(folder.exists("Journal/Trips/Brno.md"))
        #expect(panel.area == .files)
    }

    @Test func aTrashedNoteKeepsThePanel() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder, notes: "Plans.md")
        defer { session.stop() }
        let panel = Panel(session, shows: .files)
        try await session.moveToTrash("Plans.md")
        #expect(panel.update())
        #expect(session.activeContent == .journal)
        #expect(panel.area == .files)
    }

    @Test(arguments: [true, false])
    func severalTrashedItemsKeepThePanel(windowDrawsBetween: Bool) async throws {
        let folder = try vaultFolder()
        let session = try await session(folder, notes: "Budget.md", "Plans.md", "Journal/Ideas.md")
        defer { session.stop() }
        let panel = Panel(session, shows: .files)
        let paths = ["Journal", "Plans.md", "Budget.md"]
        if windowDrawsBetween {
            for path in paths {
                _ = try await session.trashItem(path)
                panel.update()
            }
        } else {
            #expect(await session.moveItemsToTrash(paths).failures.isEmpty)
            #expect(panel.update())
        }
        #expect(session.activeContent == .journal)
        #expect(panel.area == .files)
    }

    @Test func aTrashedAttachmentKeepsThePanel() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.select("Map.png")
        #expect(session.openAttachmentPath == "Map.png")
        let panel = Panel(session, shows: .files)
        try await session.moveToTrash("Map.png")
        #expect(panel.update())
        #expect(session.activeContent == .journal)
        #expect(panel.area == .files)
    }

    /// The watcher can report the attachment gone while its move to the trash still runs.
    @Test func aTrashedAttachmentThatTheWatcherMissesFirstKeepsThePanel() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.select("Map.png")
        let panel = Panel(session, shows: .files)
        session.items.beingTrashed.insert("Map.png")
        try folder.remove("Map.png")
        await session.handle([.changed("Map.png")])
        #expect(panel.update())
        #expect(session.activeContent == .journal)
        #expect(panel.area == .files)
    }

    @Test func anotherWindowOfTheVaultKeepsItsPanel() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let other = try await self.session(folder, notes: "Journal/Ideas.md")
        defer { other.stop() }
        let panel = Panel(other, shows: .files)
        try await session.moveToTrash("Journal")
        #expect(await eventually { panel.update() || other.activeContent == .journal })
        panel.update()
        #expect(other.activeContent == .journal)
        #expect(panel.area == .files)
    }

    @Test func whatTheUserOpensAfterTheTrashIsFollowed() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder, notes: "Plans.md", "Journal/Ideas.md")
        defer { session.stop() }
        let journal = try #require(session.tabs.first?.id)
        let panel = Panel(session, shows: .files)

        // The window did not draw itself between the trash and the click on another tab.
        try await session.moveToTrash("Journal")
        session.activateTab(journal)
        panel.update()
        #expect(panel.area == .journals)

        session.open("Plans.md")
        panel.update()
        #expect(panel.area == .files)
        try await session.moveToTrash("Plans.md")
        panel.update()
        #expect(panel.area == .files)
        // A click into the page that the trash brought, and the tab that is chosen later.
        #expect(panel.follow.areaAfterContentClick(session.activeContent, current: panel.area) == .journals)
        session.open("Budget.md", inNewTab: true)
        panel.update()
        session.activateTab(journal)
        panel.update()
        #expect(panel.area == .journals)
    }

    /// `Journal` is a part of the name `Journals`: nothing of the journal may go with the folder.
    @Test func theJournalWithALongerNameStaysAsItWas() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder, notes: "Journal/Ideas.md")
        defer { session.stop() }
        session.setExpanded("Journals", true)
        let store = JournalStore(vault: session.vault)
        let marks = store.marks()
        #expect(marks.journals.map(\.path) == ["Journals"])

        try await session.moveToTrash("Journal")
        #expect(store.marks() == marks)
        #expect(folder.exists("Journals/2026-12-30.md"))
        #expect(!folder.exists("Journal"))
        #expect(session.expanded.contains("Journals"))
        #expect(session.shownJournalPath == "Journals")
        try await session.restoreLastTrashed()
        #expect(store.marks() == marks)
    }
}
