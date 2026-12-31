import Foundation
import IndexKit
import Testing

@testable import SharedUI

/// "Recent" (#1335): the rows stay while the list is held, and the ribbon and the rail have the item.
@MainActor @Suite struct RecentNotesTests {
    private static func note(_ path: String, _ time: Double) -> RecentlyEditedNote {
        RecentlyEditedNote(path: path, modified: Date(timeIntervalSince1970: time))
    }

    @Test func rowsStayWhileTheListIsHeld() {
        let list = RecentNotesList()
        let first = [Self.note("A.md", 2), Self.note("B.md", 1)]
        let later = [Self.note("B.md", 3), Self.note("A.md", 2)]
        list.update(first)
        list.hold(true)
        list.update(later)
        #expect(list.rows == first)
        list.hold(false)
        #expect(list.rows == later)
        list.update(first)
        #expect(list.rows == first)
    }

    @Test func anEmptyHeldListShowsWhatArrives() {
        let list = RecentNotesList()
        list.hold(true)
        list.update([])
        list.update([Self.note("A.md", 1)])
        #expect(list.rows?.count == 1)
    }

    @Test func theItemIsRightBelowFavorites() throws {
        let ribbon = RibbonItem.allCases
        #expect(ribbon.firstIndex(of: .recent) == ribbon.firstIndex(of: .favorites).map { $0 + 1 })
        let rail = RailItem.places(hasHomePage: false, dailyNotes: false)
        #expect(rail.firstIndex(of: .recent) == rail.firstIndex(of: .favorites).map { $0 + 1 })
        #expect(RailItem.recent.column == .recent)
        let view = try Self.appSource("Apps/Note62-macOS/RibbonView.swift")
        let favorites = try #require(view.range(of: "sectionButton(.favorites,"))
        let recent = try #require(view.range(of: "sectionButton(.recent,"))
        let search = try #require(view.range(of: "item: .search,"))
        #expect(favorites.lowerBound < recent.lowerBound)
        #expect(recent.lowerBound < search.lowerBound)
    }

    /// A vault whose files have the times 1, 2, 3 ... in the order they are given.
    private static func vault(_ paths: [String]) throws -> TempFolder {
        let folder = try TempFolder()
        for (index, path) in paths.enumerated() {
            try folder.write(path, "text")
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: Double(1_700_000_000 + index))],
                ofItemAtPath: folder.url.appendingPathComponent(path).path)
        }
        return folder
    }

    private static func shown(_ session: VaultSession) async -> [String] {
        session.shownRecentNotes(await session.recentlyEditedNotes() ?? []).map(\.path)
    }

    @Test func theNewestFifteenNotesWithDailyAndLockedOnes() async throws {
        let notes = (1...16).map { "N\($0).md" }
        let folder = try Self.vault(notes + ["Daily/2026-01-02.md", "photo.png", "Secret.md.n62lock"])
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let shown = await Self.shown(session)
        let newest = ["Secret.md.n62lock", "Daily/2026-01-02.md"] + notes.reversed().prefix(13)
        #expect(shown == newest)
    }

    @Test func theTrashIsLeftOutAndARenameIsNoEdit() async throws {
        let folder = try Self.vault(["A.md", "B.md", "C.md"])
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        _ = try await session.moveToTrash("C.md")
        let rename = try #require(session.renameModel(for: "A.md"))
        rename.name = "Z"
        await rename.submit()
        if case .preview = rename.phase { await rename.confirm() }
        #expect(await eventuallyQuery { await Self.shown(session) == ["B.md", "Z.md"] })
    }

    /// A synchronization, an agent or another app writes the file: the list follows.
    @Test func aChangeOnTheDiskMovesTheNoteToTheTop() async throws {
        let folder = try Self.vault(["A.md", "B.md"])
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await Self.shown(session) == ["B.md", "A.md"])
        let revision = session.indexRevision
        try folder.write("A.md", "changed elsewhere")
        #expect(await eventuallyQuery { await Self.shown(session) == ["A.md", "B.md"] })
        // The index has the change before the session learns about it: the lists read again when the revision rises.
        #expect(await eventually { session.indexRevision > revision })
    }

    private static func appSource(_ path: String) throws -> String {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }
}
