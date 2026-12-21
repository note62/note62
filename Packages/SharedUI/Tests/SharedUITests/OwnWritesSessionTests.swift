import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The same causes as in `OwnWritesTests`, through a session with the real watcher: nothing is called by hand.
@MainActor
@Suite struct OwnWritesSessionTests {
    private func session(_ folder: TempFolder, autosave: Duration) async throws -> VaultSession {
        let vault = try Vault.open(at: folder.url)
        let session = VaultSession(vault: vault, watcherBackend: .polling(interval: 0.05), autosaveDelay: autosave)
        await session.start()
        return session
    }

    private func open(_ session: VaultSession, _ path: String) async -> (OpenNote, FakeBuffer)? {
        session.select(path)
        guard await eventually({ session.openNote?.path == path }), let note = session.openNote else { return nil }
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        return (note, buffer)
    }

    /// Typing for a while: every autosave comes back through the watcher while the user goes on typing.
    @Test(.timeLimit(.minutes(1)))
    func typingWhileTheNoteIsSavedAndReportedBackNeverAsksAboutTheDisk() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await session(folder, autosave: .milliseconds(30))
        defer { session.stop() }
        let (note, buffer) = try #require(await open(session, "A.md"))
        for _ in 0..<60 {
            buffer.type("a", in: note)
            try await Task.sleep(for: .milliseconds(20))
            #expect(note.conflict == nil)
        }
        #expect(await eventually { note.status == .saved })
        // Give the watcher time to report the last write too.
        try await Task.sleep(for: .milliseconds(400))
        #expect(note.conflict == nil)
        #expect(buffer.text == withID("# A\n" + String(repeating: "a", count: 60)))
    }

    /// A task changed from a view, a link rewritten, a property set: the app writes the open note by itself while
    /// the editor has unsaved changes.
    @Test(.timeLimit(.minutes(1)))
    func anEditByTheAppOfTheOpenNoteWithUnsavedChangesIsNotAskedAbout() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] one\n- [ ] two\n- [ ] three\n")
        let session = try await session(folder, autosave: .seconds(3600))
        defer { session.stop() }
        let (note, buffer) = try #require(await open(session, "A.md"))
        buffer.type("tail", in: note)
        let before = "- [ ] one\n- [ ] two\n- [ ] three\n"
        try session.vault.replaceNote(
            "- [x] one\n- [ ] two\n- [ ] three\n", at: "A.md", ifUnchangedFrom: before)
        #expect(await eventually { buffer.text.contains("- [x] one") })
        #expect(note.conflict == nil)
        #expect(buffer.text == withID("- [x] one\n- [ ] two\n- [ ] three\ntail"))
        #expect(note.isDirty)
    }

    /// Somebody else (another app) writes the open note while it has unsaved changes: the user still decides.
    @Test(.timeLimit(.minutes(1)))
    func aWriteByAnotherAppIsStillAskedAbout() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "one\n")
        let session = try await session(folder, autosave: .seconds(3600))
        defer { session.stop() }
        let (note, buffer) = try #require(await open(session, "A.md"))
        buffer.type("tail", in: note)
        try folder.write("A.md", "one\nfrom another app\n")
        #expect(await eventually { note.conflict != nil })
    }
}
