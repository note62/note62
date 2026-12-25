import Foundation
import Testing
import VaultKit

@testable import EditorKit
@testable import SharedUI

@MainActor
private func session(_ folder: TempFolder, store: (any WorkspaceStore)? = nil) async throws -> VaultSession {
    let vault = try Vault.open(at: folder.url)
    let session = VaultSession(
        vault: vault, watcherBackend: .polling(interval: 0.1), autosaveDelay: .milliseconds(60),
        workspaceStore: store)
    await session.start()
    return session
}

@MainActor
private func notes() throws -> TempFolder {
    let folder = try TempFolder()
    for name in ["A", "B", "C", "D"] { try folder.write("\(name).md", "# \(name)\n") }
    return folder
}

@MainActor
private func shows(_ session: VaultSession, _ path: String) async -> Bool {
    await eventually { session.openNote?.path == path }
}

@MainActor
private func tabs(_ session: VaultSession) -> [String] {
    session.tabs.map { ($0.path ?? "-") + ($0.isTemporary ? "?" : "") }
}

@MainActor
@Suite struct TemporaryTabTests {
    @Test func aPlainOpeningReplacesTheTemporaryTab() async throws {
        let folder = try notes()
        let session = try await session(folder)
        defer { session.stop() }

        session.select("A.md")
        #expect(tabs(session) == ["A.md?"])
        session.open("B.md")
        #expect(tabs(session) == ["B.md?"])
        #expect(await shows(session, "B.md"))
        // Back and forward work in it.
        session.goBack()
        #expect(tabs(session) == ["A.md?"])
    }

    @Test func aPermanentTabIsNotReplacedAndTheTemporaryOneIsReused() async throws {
        let folder = try notes()
        let session = try await session(folder)
        defer { session.stop() }

        session.open("A.md", inNewTab: true)
        session.select("B.md")
        #expect(tabs(session) == ["A.md", "B.md?"])
        session.activateTab(session.tabs[0].id)
        session.open("C.md")
        #expect(tabs(session) == ["A.md", "C.md?"])
        #expect(session.activeTabID == session.tabs[1].id)
        // A note a tab shows already is not opened twice.
        session.select("A.md")
        #expect(tabs(session) == ["A.md", "C.md?"])
        #expect(session.activeTabID == session.tabs[0].id)
        // A new tab asked for a note of the temporary tab keeps it.
        session.open("C.md", inNewTab: true)
        #expect(tabs(session) == ["A.md", "C.md"])
    }

    @Test func typingKeepsTheTabAndTheTextIsSaved() async throws {
        let folder = try notes()
        let session = try await session(folder)
        defer { session.stop() }

        let (note, buffer) = try #require(await openForEditing(session, "A.md"))
        #expect(tabs(session) == ["A.md?"])
        buffer.type("typed", in: note)
        #expect(tabs(session) == ["A.md"])
        // The next click opens beside it; the typed text is written.
        session.select("B.md")
        #expect(tabs(session) == ["A.md", "B.md?"])
        #expect(await eventually { (try? session.vault.readNote(at: "A.md"))?.contains("typed") == true })
    }

    @Test func aChangeFromOutsideDoesNotKeepTheTab() async throws {
        let folder = try notes()
        let session = try await session(folder)
        defer { session.stop() }

        session.select("A.md")
        #expect(await shows(session, "A.md"))
        try folder.write("A.md", "# A\n\nfrom another device\n")
        #expect(await eventually { session.openNote?.text.contains("another device") == true })
        #expect(tabs(session) == ["A.md?"])
    }

    @Test func aPropertyNotConfirmedYetKeepsTheTab() async throws {
        let folder = try notes()
        try folder.write("A.md", "---\nstatus: old\n---\n# A\n")
        let session = try await session(folder)
        defer { session.stop() }

        session.select("A.md")
        #expect(await shows(session, "A.md"))
        let note = try #require(session.openNote)
        let buffer = ViewLikeBuffer()
        buffer.session = note.editor
        note.editor.attach(buffer)
        let form = NotePropertiesModel()
        form.read(note)
        #expect(form.follow(session))
        form.type("new", in: try #require(form.state.properties.first { $0.key == "status" }))
        session.select("B.md")
        #expect(tabs(session) == ["A.md", "B.md?"])
        #expect(await eventually { (try? session.vault.readNote(at: "A.md"))?.contains("status: new") == true })
    }

    @Test func aDragThatDoesNotMoveTheTabKeepsItToo() async throws {
        let folder = try notes()
        let session = try await session(folder)
        defer { session.stop() }

        session.select("A.md")
        session.moveTab(session.tabs[0].id, by: 0)
        #expect(tabs(session) == ["A.md"])
    }

    @Test func theDetailOfAHabitStaysWhenANoteIsClickedAndAfterARestart() async throws {
        let folder = try notes()
        let store = MemoryWorkspaceStore()
        let first = try await session(folder, store: store)
        first.select("A.md")
        first.showHabit(atPath: "C.md")
        first.select("B.md")
        #expect(first.tabs.map(\.view) == [nil, .habit("C.md")])
        #expect(tabs(first) == ["B.md?", "-"])
        first.stop()

        let second = try await session(folder, store: store)
        defer { second.stop() }
        #expect(second.tabs.map(\.view) == [nil, .habit("C.md")])
        #expect(tabs(second) == ["B.md?", "-"])
    }

    @Test func movingATabKeepsIt() async throws {
        let folder = try notes()
        let session = try await session(folder)
        defer { session.stop() }

        session.open("A.md", inNewTab: true)
        session.select("B.md")
        session.moveTab(session.tabs[1].id, by: -5)
        #expect(tabs(session) == ["B.md", "A.md"])
    }

    @Test func aNewNoteGetsAPermanentTab() async throws {
        let folder = try notes()
        let session = try await session(folder)
        defer { session.stop() }

        session.select("A.md")
        await session.createNote(named: "New")
        #expect(tabs(session) == ["A.md?", "New.md"])
    }

    @Test func theTemporaryTabIsRestoredAndOlderTabsArePermanent() async throws {
        let folder = try notes()
        let store = MemoryWorkspaceStore()
        let first = try await session(folder, store: store)
        first.open("A.md", inNewTab: true)
        first.select("B.md")
        first.stop()

        let second = try await session(folder, store: store)
        defer { second.stop() }
        #expect(tabs(second) == ["A.md", "B.md?"])

        // A tab saved before there were temporary tabs has no flag.
        let data = try JSONEncoder().encode(second.tabs[1])
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["isTemporary"] = nil
        let old = try JSONDecoder().decode(NoteTab.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(!old.isTemporary)
        #expect(old.path == "B.md")
    }
}
