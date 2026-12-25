import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// Switching or closing a vault or a window while the typed text can be written nowhere (#1264). Synthetic data only.
@MainActor @Suite struct LeaveVaultTests {
    @MainActor private final class Questions {
        var asked: [[String]] = []
    }

    private func makeModel(_ questions: Questions, discards: Bool) -> AppModel {
        let model = AppModel(
            store: InMemoryVaultStore(), bookmarks: FakeBookmarks().service,
            welcomeNote: { WelcomeNote(fileName: "Welcome.md", text: "") },
            watcherBackend: .polling(interval: 3600))
        model.confirmDiscard = { notes in
            questions.asked.append(notes)
            return discards
        }
        return model
    }

    private func setMode(_ folder: TempFolder, _ mode: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.url.path)
    }

    private func holdsTypedText(_ folder: TempFolder) throws -> Bool {
        try FileManager.default.subpathsOfDirectory(atPath: folder.url.path).contains { path in
            (try? Data(contentsOf: folder.url.appendingPathComponent(path)))?.range(of: Data("typed-text".utf8)) != nil
        }
    }

    /// A note with its text view, which the editor holds weakly: a test keeps both to the end.
    private struct Typed {
        let note: OpenNote
        let buffer: FakeBuffer
    }

    /// Types into a note of the open vault.
    private func type(in model: AppModel) async throws -> Typed {
        let session = try #require(model.session)
        let (note, buffer) = try #require(await openForEditing(session, "a.md"))
        buffer.type("typed-text\n", in: note)
        return Typed(note: note, buffer: buffer)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func typedTextSurvivesLeavingTheVault(switching: Bool) async throws {
        let first = try TempFolder()
        try first.write("a.md", "start\n")
        let second = try TempFolder()
        let questions = Questions()
        let model = makeModel(questions, discards: false)
        await model.open(folder: first.url)
        let session = try #require(model.session)
        defer { model.shutdown() }
        let typed = try await type(in: model)
        try setMode(first, 0o500)
        defer { try? setMode(first, 0o700) }

        if switching {
            await model.open(folder: second.url)
        } else {
            model.closeVault()
            while questions.asked.isEmpty { await Task.yield() }
            while model.leaveDecision != nil { await Task.yield() }
        }

        #expect(questions.asked == [["a.md"]])
        #expect(model.session === session)
        #expect(typed.note.isDirty)
        #expect(typed.buffer.text.contains("typed-text"))
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func discardingLeavesTheVault(switching: Bool) async throws {
        let first = try TempFolder()
        try first.write("a.md", "start\n")
        let second = try TempFolder()
        let questions = Questions()
        let model = makeModel(questions, discards: true)
        await model.open(folder: first.url)
        let session = try #require(model.session)
        defer { model.shutdown() }
        let typed = try await type(in: model)
        defer { withExtendedLifetime(typed) {} }
        try setMode(first, 0o500)
        defer { try? setMode(first, 0o700) }

        if switching {
            await model.open(folder: second.url)
        } else {
            model.closeVault()
            while model.session != nil { await Task.yield() }
        }

        #expect(questions.asked == [["a.md"]])
        #expect(model.session !== session)
        #expect((model.session != nil) == switching)
    }

    /// A vault that takes the text is left without a question; also a switch the app starts itself (`open(recentID:)`,
    /// the way of notifications and links) asks only when text is at risk.
    @Test(.timeLimit(.minutes(1)))
    func aWritableVaultIsLeftWithoutAQuestion() async throws {
        let first = try TempFolder()
        try first.write("a.md", "start\n")
        let second = try TempFolder()
        let questions = Questions()
        let model = makeModel(questions, discards: false)
        await model.open(folder: second.url)
        let other = try #require(model.session?.vault.id)
        await model.open(folder: first.url)
        defer { model.shutdown() }
        let typed = try await type(in: model)
        defer { withExtendedLifetime(typed) {} }

        #expect(await model.open(recentID: other))
        #expect(model.session?.vault.id == other)
        #expect(questions.asked.isEmpty)
        #expect(try holdsTypedText(first))
    }

    @Test(.timeLimit(.minutes(1)))
    func aSwitchStartedByTheAppStaysWithTheText() async throws {
        let first = try TempFolder()
        try first.write("a.md", "start\n")
        let second = try TempFolder()
        let questions = Questions()
        let model = makeModel(questions, discards: false)
        await model.open(folder: second.url)
        let other = try #require(model.session?.vault.id)
        await model.open(folder: first.url)
        let session = try #require(model.session)
        defer { model.shutdown() }
        let typed = try await type(in: model)
        defer { withExtendedLifetime(typed) {} }
        try setMode(first, 0o500)
        defer { try? setMode(first, 0o700) }

        #expect(await model.open(recentID: other) == false)
        #expect(questions.asked == [["a.md"]])
        #expect(model.session === session)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func closingAWindowAsks(discards: Bool) async throws {
        let first = try TempFolder()
        try first.write("a.md", "start\n")
        let model = makeModel(Questions(), discards: false)
        await model.open(folder: first.url)
        defer { model.shutdown() }
        let typed = try await type(in: model)
        defer { withExtendedLifetime(typed) {} }
        try setMode(first, 0o500)
        defer { try? setMode(first, 0o700) }

        var asked: [[String]] = []
        let closes = model.mayCloseWindow { notes in
            asked.append(notes)
            return discards
        }
        #expect(closes == discards)
        #expect(asked == [["a.md"]])
    }

    @Test(.timeLimit(.minutes(1)))
    func aLockedNoteIsAskedAboutAndGetsNoReadableCopy() async throws {
        let folder = try lockNotesFolder()
        let questions = Questions()
        let model = AppModel(
            store: InMemoryVaultStore(), bookmarks: FakeBookmarks().service,
            welcomeNote: { WelcomeNote(fileName: "Welcome.md", text: "") },
            watcherBackend: .polling(interval: 3600), lockServices: lockServices())
        model.confirmDiscard = { notes in
            questions.asked.append(notes)
            return false
        }
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        defer { model.shutdown() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")
        let (note, buffer) = try #require(await openForEditing(session, "Secret.md.n62lock"))
        buffer.type("typed-text\n", in: note)
        defer { withExtendedLifetime(buffer) {} }
        try setMode(folder, 0o500)
        defer { try? setMode(folder, 0o700) }

        model.closeVault()
        while questions.asked.isEmpty || model.leaveDecision != nil { await Task.yield() }

        #expect(questions.asked == [["Secret.md.n62lock"]])
        #expect(model.session === session)
        try setMode(folder, 0o700)
        #expect(try !holdsTypedText(folder))
    }
}
