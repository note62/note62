#if canImport(AppKit)
import Foundation
import SwiftUI
import Testing
import VaultKit

@testable import SharedUI

/// An entry of the timeline opens for reading on the Mac (#1546); every other note keeps the mode of the window.
@MainActor
@Suite struct JournalEntryReadingTests {
    /// The mode of the window for all notes, as the app keeps it.
    private final class Window {
        var mode: ViewMode
        init(_ mode: ViewMode) { self.mode = mode }
    }

    private let entry = "Diary/2026-12-29.md"
    private let note = "Life/Note.md"

    private func shown(_ session: VaultSession, _ window: Window) -> Binding<ViewMode> {
        session.shownMode(Binding(get: { window.mode }, set: { window.mode = $0 }))
    }

    @Test(arguments: [ViewMode.editor, .split, .preview])
    func anEntryOfTheTimelineIsReadAndOtherNotesKeepTheirMode(mode: ViewMode) async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        let window = Window(mode)
        let shown = shown(session, window)
        session.showJournal(atPath: "Diary")
        session.openEntry(entry)
        #expect(await eventually { session.openNote?.path == entry })
        #expect(shown.wrappedValue == .preview)

        // To the editor and back, with the switch of the window.
        shown.wrappedValue = .editor
        #expect(shown.wrappedValue == .editor)
        shown.wrappedValue = shown.wrappedValue.toggled
        #expect(shown.wrappedValue == .preview)
        #expect(window.mode == mode, "the mode of the window is not touched")

        session.open(note)
        #expect(await eventually { session.openNote?.path == note })
        #expect(session.entryMode == nil && shown.wrappedValue == mode)
        shown.wrappedValue = .split
        #expect(window.mode == .split, "the switch of another note changes the window")
        session.goBack()
        #expect(await eventually { session.openNote?.path == entry })
        #expect(shown.wrappedValue == .preview)
    }

    @Test func aNewTabIsReadToo() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        session.open(note)
        let tabs = session.tabs.count
        session.openEntry(entry, inNewTab: true)
        #expect(session.tabs.count == tabs + 1 && session.activeTab?.isTemporary == false)
        #expect(await eventually { session.openNote?.path == entry })
        #expect(session.entryMode == .preview)
        let tab = try #require(session.activeTabID)
        session.open(note)
        #expect(await eventually { session.openNote?.path == note })
        #expect(session.entryMode == nil)
        session.activateTab(tab)
        #expect(await eventually { session.openNote?.path == entry })
        #expect(session.entryMode == .preview, "the tab remembers it")
    }

    /// The tree, the search and a link open the note as before, also one that a tab shows for reading.
    @Test func openedFromElsewhereTheEntryIsANoteLikeAnyOther() async throws {
        let folder = try TempFolder()
        let session = try await journalSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        session.openEntry(entry)
        #expect(await eventually { session.openNote?.path == entry })
        #expect(session.entryMode == .preview)
        session.select(entry)
        #expect(session.entryMode == nil)
        session.openEntry(entry)
        #expect(session.entryMode == .preview, "from the timeline again")
        session.open(entry)
        #expect(session.entryMode == nil)

        session.openEntry(entry, inNewTab: true)
        session.open(note)
        session.select(entry)
        #expect(await eventually { session.openNote?.path == entry })
        #expect(session.entryMode == nil, "the tab that had it for reading was activated")
    }

    @Test func theModeStaysWithTheEntryWhenItMovesAndInTheSavedTabs() async throws {
        var history = NavigationHistory()
        history.visit(entry)
        history.setEntryMode(.preview)
        history.replacePath(entry, with: entry + ".n62lock")
        #expect(history.current?.entryMode == .preview)
        let saved = try JSONDecoder().decode(NavigationHistory.self, from: JSONEncoder().encode(history))
        #expect(saved == history)
        let old = Data(#"{"entries":[{"path":"a.md","line":3}],"index":0}"#.utf8)
        #expect(try JSONDecoder().decode(NavigationHistory.self, from: old).current?.entryMode == nil)
    }

    @Test func theEntryShowsItsDateAndPlaceAndNoProperties() throws {
        let text = "---\nid: 0198\nplace: \"Old  Town\"\n---\nCalm\n\n- [ ] Call\n\n![[a.png]]\n"
        let reading = try #require(JournalEntryReading(path: "Diary/2026-12-29 2.md.n62lock", text: text))
        #expect(reading.date == JournalDate(year: 2026, month: 12, day: 29) && reading.place == "Old Town")
        #expect(reading.text == "\n\n\n\nCalm\n\n- [ ] Call\n\n![[a.png]]\n")

        let windows = try #require(JournalEntryReading(path: entry, text: "---\r\nid: 1\r\n---\r\nCalm\r\n"))
        #expect(windows.text == "\n\n\nCalm\r\n" && windows.place.isEmpty)
        let plain = try #require(JournalEntryReading(path: entry, text: "Calm\n"))
        #expect(plain.text == "Calm\n" && plain.place.isEmpty)
        #expect(JournalEntryReading(path: note, text: text) == nil)
    }

    @Test func aClosedJournalStaysClosed() async throws {
        let fixture = try await JournalFixture()
        let session = fixture.session
        defer { session.stop() }
        session.openEntry(JournalFixture.entry)
        #expect(await eventually { session.note == .locked(path: JournalFixture.entry) })
        #expect(session.openNote == nil)
    }
}
#endif
