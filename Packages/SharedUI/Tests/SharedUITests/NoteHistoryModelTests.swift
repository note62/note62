import AgentKit
import Foundation
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

private struct FakeRepository: NoteHistoryRepository {
    var list: [NoteHistoryCommit] = []
    var head: NoteHistoryText = .missing

    func commits(of path: String) async -> [NoteHistoryCommit] { list }
    func differsFromHead(_ path: String, current: String) async -> Bool {
        if case .text(let text) = head { return text != current }
        return false
    }
    func headText(of path: String) async -> NoteHistoryText { head }
    func text(of path: String, commit: String) async -> NoteHistoryText { .tooLarge }
}

@MainActor
private func session(_ folder: TempFolder, history: TempFolder) async throws -> VaultSession {
    let vault = try Vault.open(at: folder.url)
    let session = VaultSession(
        vault: vault, watcherBackend: .polling(interval: 0.1), indexLocation: .none,
        versionHistoryDirectory: history.url, dayNotifications: NotificationCenter())
    await session.start()
    return session
}

private func keep(_ text: String, of path: String, in directory: URL) async throws {
    let history = SharedVersionHistories.history(directory: directory, deviceName: "Phone")
    try await history.preserve(path: path, data: Data(text.utf8), reason: .saved)
}

/// Selects the only version and waits for its comparison.
@MainActor
private func compareFirst(_ model: NoteHistoryModel) async {
    model.selection = model.shownEntries.first?.id
    _ = await eventually { model.comparison != .loading && model.comparison != .none }
}

@Suite struct NoteHistorySourceTests {
    @Test func sourcesListOnlyWhatHasVersions() {
        #expect(NoteHistorySource.available(appVersions: 0, gitCommits: 0, repositoryAvailable: true).isEmpty)
        #expect(NoteHistorySource.available(appVersions: 3, gitCommits: 0, repositoryAvailable: true) == [.app])
        #expect(NoteHistorySource.available(appVersions: 0, gitCommits: 2, repositoryAvailable: true) == [.git])
        #expect(NoteHistorySource.available(appVersions: 3, gitCommits: 2, repositoryAvailable: true) == [.app, .git])
        #expect(NoteHistorySource.available(appVersions: 3, gitCommits: 2, repositoryAvailable: false) == [.app])
    }

    @Test func gitIsPreferredWhenBothExist() {
        #expect(NoteHistorySource.preferred(from: [.app, .git]) == .git)
        #expect(NoteHistorySource.preferred(from: [.app]) == .app)
        #expect(NoteHistorySource.preferred(from: []) == nil)
    }
}

@MainActor
@Suite struct NoteHistoryModelTests {
    @Test func aClosedNoteIsComparedWithItsFile() async throws {
        let (folder, directory) = (try TempFolder(), try TempFolder())
        try folder.write("A.md", "one\ntwo\n")
        try await keep("one\n", of: "A.md", in: directory.url)
        let session = try await session(folder, history: directory)
        defer { session.stop() }

        let model = try #require(try await session.noteHistory(for: "A.md"))
        await model.load()
        #expect(model.sources == [.app])
        #expect(model.shownEntries.map(\.detail) == ["Phone"])
        #expect(model.shownEntries.first?.date != nil)
        await compareFirst(model)
        guard case .rows(let rows) = model.comparison else {
            Issue.record("no difference")
            return
        }
        #expect(rows.contains { $0.content == .line(.added, "two") })
    }

    @Test func anOpenNoteIsComparedWithWhatIsNotSavedYet() async throws {
        let (folder, directory) = (try TempFolder(), try TempFolder())
        try folder.write("A.md", "one\n")
        let session = try await session(folder, history: directory)
        defer { session.stop() }
        session.select("A.md")
        #expect(await eventually { session.openNote != nil })
        let note = try #require(session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        try await keep(note.text, of: "A.md", in: directory.url)
        buffer.type("typed", in: note)
        #expect(note.status != .saved)

        let model = try #require(try await session.noteHistory(for: "A.md"))
        await model.load()
        await compareFirst(model)
        guard case .rows(let rows) = model.comparison else {
            Issue.record("no difference")
            return
        }
        #expect(rows.contains { $0.content == .line(.added, "typed") })
    }

    @Test func theTextToCopyIsTheVersionAsStored() async throws {
        let directory = try TempFolder()
        try await keep("one\r\ntwo\r\n", of: "A.md", in: directory.url)
        let model = NoteHistoryModel(path: "A.md", currentText: "one\ntwo\n", historyDirectory: directory.url)
        await model.load()
        await compareFirst(model)
        #expect(model.comparison == .same)
        #expect(model.versionText == "one\r\ntwo\r\n")
    }

    @Test func aLockedNoteShowsNothingAndItsHistoryCloses() async throws {
        let (folder, directory) = (try TempFolder(), try TempFolder())
        try folder.write("A.md", "secret\n")
        try await keep("secret\n", of: "A.md", in: directory.url)
        try await keep("sealed", of: "A.md.n62lock", in: directory.url)
        let session = try await session(folder, history: directory)
        defer { session.stop() }
        #expect(session.offersHistory(for: "A.md"))
        #expect(session.keepsHistoryShown(of: "A.md"))

        // What locking does to the files: the plain note is gone and the locked one is there.
        try folder.write("A.md.n62lock", "sealed")
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("A.md"))
        #expect(await eventually { !session.keepsHistoryShown(of: "A.md") })
        #expect(!session.offersHistory(for: "A.md.n62lock"))
        #expect(try await session.noteHistory(for: "A.md.n62lock") == nil)

        let model = NoteHistoryModel(path: "A.md.n62lock", currentText: "", historyDirectory: directory.url)
        await model.load()
        #expect(model.sources.isEmpty)
        #expect(model.shownEntries.isEmpty)
    }

    @Test func anEmptyHistoryHasNoSource() async throws {
        let directory = try TempFolder()
        let model = NoteHistoryModel(path: "A.md", currentText: "one\n", historyDirectory: directory.url)
        await model.load()
        #expect(!model.isLoading)
        #expect(model.sources.isEmpty)
        #expect(model.source == nil)
        #expect(model.comparison == .none)
    }

    @Test func gitCommitsAndUncommittedChangesComeFromTheRepository() async throws {
        let directory = try TempFolder()
        let commit = NoteHistoryCommit(id: "abc", summary: "First", authorName: "A", date: Date())
        let model = NoteHistoryModel(
            path: "A.md", currentText: "new\n", historyDirectory: directory.url,
            repository: FakeRepository(list: [commit], head: .text("old\n")))
        await model.load()
        #expect(model.source == .git)
        #expect(model.shownEntries.map(\.id) == ["git:head", "git:abc"])
        await compareFirst(model)
        #expect(model.versionText == "old\n")
        model.selection = "git:abc"
        #expect(await eventually { model.comparison == .tooLarge })
    }
}
