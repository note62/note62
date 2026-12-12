import AgentKit
import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// The history of conversations in the panel (docs/08): saving, opening, deleting, the retention, and the conversations
/// that held a note protected later (docs/16). Every agent here is a script.
@MainActor
@Suite struct AgentPanelHistoryTests {
    static let account = ClaudeConfiguration().apiKeyAccount

    /// A vault with notes, a lock, a history folder and a panel over a scripted provider.
    struct Setup {
        let folder: TempFolder
        let history: URL
        let session: VaultSession
        let settings: AgentSettingsModel
        let provider: ScriptedAgentProvider
        let panel: AgentPanelModel
        let note: NoteBox
    }

    /// The note the "editor" has open.
    @MainActor final class NoteBox {
        var path: String?
        var selection: String?
    }

    private func setup(
        _ answers: [[ScriptedAgentProvider.Step]], lock: Bool = false, files: [String: String] = [:]
    ) async throws -> Setup {
        let folder = try lockNotesFolder()
        for (path, text) in files { try folder.write(path, text) }
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        if lock { _ = try await session.locks.setUp(password: "pw", withRecovery: false) }
        let settings = AgentSettingsModel(
            store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore([Self.account: "sk-ant-test-key"]))
        await settings.refreshKey()
        let provider = ScriptedAgentProvider(answers)
        let history = folder.url.deletingLastPathComponent().appendingPathComponent("history-" + UUID().uuidString)
        let note = NoteBox()
        let panel = AgentPanelModel(
            vault: session.vault, settings: settings, indexProvider: { [weak session] in session?.index },
            context: {
                AgentComposerContext(
                    note: note.path,
                    selection: note.selection.flatMap { text in note.path.map { .init(path: $0, text: text) } })
            },
            providerFactory: { _, _ in provider },
            protectedPaths: { [weak session] in session?.protectedPaths ?? [] },
            history: AgentHistoryConfiguration(session: session, directory: history))
        return Setup(
            folder: folder, history: history, session: session, settings: settings, provider: provider, panel: panel,
            note: note)
    }

    private func finish(_ setup: Setup) {
        setup.panel.shutdown()
        setup.session.stop()
        try? FileManager.default.removeItem(at: setup.history)
        withExtendedLifetime(setup.folder) {}
    }

    private func ask(_ setup: Setup, _ text: String) async -> Bool {
        setup.panel.draft = text
        setup.panel.send()
        let done = await eventually { !setup.panel.isRunning }
        setup.panel.saveHistoryNow()
        return done
    }

    private func files(_ setup: Setup) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: setup.history.path)) ?? []).sorted()
    }

    // MARK: Saving and opening

    @Test func aConversationIsSavedAndShownInTheListWhenANewOneStarts() async throws {
        let setup = try await setup([[.text("Hello.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "  Plan the garden  "))
        // The open conversation is not in the list; it is already on disk.
        setup.panel.refreshHistory()
        #expect(setup.panel.historyItems.isEmpty)
        #expect(files(setup).count == 1)

        setup.panel.newConversation()
        #expect(setup.panel.entries.isEmpty)
        setup.panel.refreshHistory()
        #expect(setup.panel.historyItems.count == 1)
        guard case .conversation(let title, _)? = setup.panel.historyItems.first?.content else {
            Issue.record("expected a readable conversation")
            return
        }
        #expect(title == "Plan the garden")
    }

    @Test func aConversationOfTheHistoryContinuesWithItsMessages() async throws {
        let setup = try await setup([[.text("First answer.")], [.text("Second answer.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "First question"))
        setup.panel.newConversation()
        let id = try #require(
            { () -> UUID? in
                setup.panel.refreshHistory(); return setup.panel.historyItems.first?.id
            }())

        #expect(setup.panel.openConversation(id) == .opened)
        #expect(
            setup.panel.entries.map(\.kind) == [
                .user(text: "First question", note: nil, selectionCharacters: nil), .assistant(text: "First answer."),
            ])
        #expect(await ask(setup, "Second question"))
        // The model got what was said before: it is not a conversation of one message.
        let messages = try #require(setup.provider.requests.last?.messages)
        #expect(messages.map(\.text).contains { $0.contains("First question") })
        #expect(messages.map(\.text).contains { $0.contains("First answer.") })
        #expect(messages.last?.text.contains("Second question") == true)
        // It is the same file: the conversation was continued, not copied.
        #expect(files(setup).count == 1)
    }

    @Test func aConversationCanBeDeletedOneByOneAndAllAtOnce() async throws {
        let setup = try await setup([[.text("A.")], [.text("B.")], [.text("C.")]])
        defer { finish(setup) }
        for question in ["one", "two", "three"] {
            #expect(await ask(setup, question))
            setup.panel.newConversation()
        }
        setup.panel.refreshHistory()
        #expect(setup.panel.historyItems.count == 3)
        let first = try #require(setup.panel.historyItems.first?.id)
        setup.panel.deleteConversation(first)
        #expect(setup.panel.historyItems.count == 2)
        #expect(files(setup).count == 2)
        setup.panel.deleteAllConversations()
        #expect(setup.panel.historyItems.isEmpty)
        #expect(files(setup).isEmpty)
    }

    @Test func theOpenConversationIsDeletedWithTheRestAndTheNextMessageStartsANewOne() async throws {
        let setup = try await setup([[.text("A.")], [.text("B.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "one"))
        setup.panel.deleteAllConversations()
        #expect(files(setup).isEmpty)
        #expect(await ask(setup, "two"))
        #expect(files(setup).count == 1)
        #expect(setup.provider.requests.last?.messages.count == 1)
    }

    @Test func aDamagedFileDoesNotBreakTheList() async throws {
        let setup = try await setup([[.text("A.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "one"))
        setup.panel.newConversation()
        try Data("{ broken".utf8).write(to: setup.history.appendingPathComponent("\(UUID()).json"))
        setup.panel.refreshHistory()
        #expect(setup.panel.historyItems.count == 1)
        #expect(setup.panel.openConversation(UUID()) == .unavailable)
    }

    // MARK: Retention

    @Test func oldConversationsAreDeletedAfterTheTimeOfTheSettings() async throws {
        let setup = try await setup([])
        defer { finish(setup) }
        let store = AgentHistoryStore(directory: setup.history)
        let old = Date().addingTimeInterval(-100 * 86_400)
        let fresh = Date().addingTimeInterval(-10 * 86_400)
        func record(_ title: String, _ date: Date) -> ConversationRecord {
            ConversationRecord(
                id: UUID(), createdAt: date, updatedAt: date, title: title,
                agent: StoredAgent(backend: "api", provider: "anthropic", acpID: nil, name: "Claude"),
                evidence: ConversationEvidence(), excludedFolders: [], protectedAtStart: [], acpSessionID: nil,
                entries: [Lossy(.user(text: title, note: nil, selectionCharacters: nil))])
        }
        try store.writePlain(record("old", old))
        try store.writePlain(record("fresh", fresh))
        // The default is 90 days.
        #expect(setup.settings.settings(for: setup.session.vault.id).historyRetentionDays == 90)
        setup.panel.refreshHistory()
        #expect(setup.panel.historyItems.count == 1)

        // "Never" keeps everything.
        try store.writePlain(record("old again", old))
        setup.settings.setHistoryRetention(days: 0, for: setup.session.vault.id)
        setup.panel.applySettings()
        setup.panel.refreshHistory()
        #expect(setup.panel.historyItems.count == 2)
        // A shorter time takes the next one.
        setup.settings.setHistoryRetention(days: 7, for: setup.session.vault.id)
        setup.panel.applySettings()
        setup.panel.refreshHistory()
        #expect(setup.panel.historyItems.isEmpty)
    }

    // MARK: Notes that the conversation holds

    @Test func theNotesThatEnteredTheConversationAreRecorded() async throws {
        let setup = try await setup([
            [.tool(name: "read_note", input: .object(["path": .string("Public.md")]))], [.text("Done.")],
        ])
        defer { finish(setup) }
        setup.note.path = "Private/One.md"
        #expect(await ask(setup, "Look"))
        let id = try #require(files(setup).first.flatMap { UUID(uuidString: String($0.prefix(36))) })
        let record = try AgentHistoryStore(directory: setup.history).readPlain(id)
        #expect(record.evidence.paths == ["Private/One.md", "Public.md"])
        #expect(!record.evidence.isOpenEnded)
    }

    @Test func aProtectedNoteNeverEntersTheConversation() async throws {
        let setup = try await setup([[.text("One.")], [.text("Two.")]], lock: true)
        defer { finish(setup) }
        try await setup.session.lockNote("Secret.md")
        // The open note and the selection of a note that is protected now.
        setup.note.path = "Secret.md"
        setup.note.selection = secret
        #expect(setup.panel.attachedContext.currentNote == nil)
        #expect(setup.panel.attachedContext.selection == nil)
        #expect(await ask(setup, "What is in the note?"))
        let sent = setup.provider.requests.flatMap(\.messages).map(\.text).joined()
        #expect(!sent.contains(secret))
        #expect(filesContaining(secret, below: setup.history).isEmpty)
        // Nor does the tool: the note is not there for it.
        let session = AgentHistoryStore(directory: setup.history)
        #expect(session.list().count == 1)
    }

    // MARK: Locked notes

    private func plainConversationAbout(_ note: String, _ setup: Setup, answer: String) async -> Bool {
        setup.note.path = note
        return await ask(setup, "Tell me about this note")
    }

    @Test func aConversationThatHeldANoteProtectedLaterIsEncryptedAndShowsNoTitle() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], lock: true)
        defer { finish(setup) }
        #expect(await plainConversationAbout("Secret.md", setup, answer: secret))
        #expect(!filesContaining(secret, below: setup.history).isEmpty)
        setup.panel.newConversation()

        try await setup.session.lockNote("Secret.md")

        // Nothing readable is left on the disk, neither the answer nor the title, and the old file is gone.
        #expect(filesContaining(secret, below: setup.history).isEmpty)
        #expect(filesContaining("Tell me about this note", below: setup.history).isEmpty)
        #expect(files(setup).count == 1)
        #expect(files(setup).allSatisfy { $0.hasSuffix(".json.n62lock") })
        setup.panel.refreshHistory()
        #expect(setup.panel.historyItems.map(\.content) == [.locked])
    }

    @Test func aLockedConversationOpensOnlyWhileTheNotesAreUnlockedAndStaysEncrypted() async throws {
        let setup = try await setup([[.text("It says \(secret).")], [.text("More.")]], lock: true)
        defer { finish(setup) }
        #expect(await plainConversationAbout("Secret.md", setup, answer: secret))
        setup.panel.newConversation()
        try await setup.session.lockNote("Secret.md")
        setup.panel.refreshHistory()
        let id = try #require(setup.panel.historyItems.first?.id)

        #expect(setup.session.locks.state == .locked)
        #expect(setup.panel.openConversation(id) == .needsUnlock)
        #expect(setup.panel.entries.isEmpty)

        try await setup.session.locks.unlock(password: "pw")
        #expect(setup.panel.openConversation(id) == .opened)
        #expect(
            setup.panel.entries.contains { $0.kind == .assistant(text: "It says \(secret).") })
        // Going on with it writes it encrypted again.
        setup.note.path = nil
        #expect(await ask(setup, "And more"))
        #expect(filesContaining("And more", below: setup.history).isEmpty)
        #expect(filesContaining(secret, below: setup.history).isEmpty)
        #expect(files(setup).count == 1)
        #expect(files(setup).allSatisfy { $0.hasSuffix(".json.n62lock") })
    }

    @Test func lockingAllNotesClosesTheOpenLockedConversation() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], lock: true)
        defer { finish(setup) }
        #expect(await plainConversationAbout("Secret.md", setup, answer: secret))
        setup.panel.newConversation()
        try await setup.session.lockNote("Secret.md")
        try await setup.session.locks.unlock(password: "pw")
        setup.panel.refreshHistory()
        let id = try #require(setup.panel.historyItems.first?.id)
        #expect(setup.panel.openConversation(id) == .opened)
        #expect(!setup.panel.entries.isEmpty)

        #expect(setup.session.lockNotes())
        setup.panel.applySettings()
        // It is gone from the memory of the panel and from the screen.
        #expect(!setup.panel.entries.contains { $0.kind == .assistant(text: "It says \(secret).") })
        #expect(setup.panel.entries.allSatisfy { if case .assistant = $0.kind { false } else { true } })
        #expect(setup.panel.conversation == nil)
    }

    @Test func protectingAnUnrelatedNoteLeavesTheConversationAlone() async throws {
        let setup = try await setup([[.text("Nothing special.")]], lock: true)
        defer { finish(setup) }
        #expect(await plainConversationAbout("Public.md", setup, answer: ""))
        setup.panel.newConversation()
        try await setup.session.lockNote("Secret.md")
        #expect(files(setup).allSatisfy { $0.hasSuffix(".json") })
        setup.panel.refreshHistory()
        guard case .conversation? = setup.panel.historyItems.first?.content else {
            Issue.record("expected a readable conversation")
            return
        }
    }

    @Test func protectingAFolderEncryptsTheConversationsThatHeldItsNotes() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], lock: true)
        defer { finish(setup) }
        #expect(await plainConversationAbout("Private/Deep/Two.md", setup, answer: secret))
        setup.panel.newConversation()
        _ = try await setup.session.lockFolder("Private")
        #expect(filesContaining(secret, below: setup.history).isEmpty)
        #expect(files(setup).allSatisfy { $0.hasSuffix(".json.n62lock") })
    }

    @Test func removingTheProtectionDoesNotDecryptTheConversation() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], lock: true)
        defer { finish(setup) }
        #expect(await plainConversationAbout("Secret.md", setup, answer: secret))
        setup.panel.newConversation()
        try await setup.session.lockNote("Secret.md")
        try await setup.session.locks.unlock(password: "pw")
        try await setup.session.unlockNotePermanently("Secret.md.n62lock")
        setup.panel.refreshHistory()
        #expect(setup.panel.historyItems.map(\.content) == [.locked])
        #expect(filesContaining(secret, below: setup.history).isEmpty)
        // It can be deleted as any other.
        setup.panel.deleteConversation(try #require(setup.panel.historyItems.first?.id))
        #expect(files(setup).isEmpty)
    }

    @Test func aNoteThatWasMovedStillCountsForTheConversation() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], lock: true)
        defer { finish(setup) }
        #expect(await plainConversationAbout("Secret.md", setup, answer: secret))
        setup.panel.newConversation()
        let rename = try #require(setup.session.renameModel(for: "Secret.md"))
        rename.name = "Moved"
        await rename.submit()
        await rename.confirm()
        #expect(FileManager.default.fileExists(atPath: setup.folder.url.appendingPathComponent("Moved.md").path))

        try await setup.session.lockNote("Moved.md")
        #expect(filesContaining(secret, below: setup.history).isEmpty)
        #expect(files(setup).allSatisfy { $0.hasSuffix(".json.n62lock") })
    }

    @Test func aNoteThatCannotBeFoundAnymoreMakesTheConversationFailClosed() async throws {
        let setup = try await setup([[.text("It says \(secret).")]], lock: true)
        defer { finish(setup) }
        #expect(await plainConversationAbout("Secret.md", setup, answer: secret))
        setup.panel.newConversation()
        // Moved outside the app: the evidence names a note that is not there.
        try FileManager.default.moveItem(
            at: setup.folder.url.appendingPathComponent("Secret.md"),
            to: setup.folder.url.appendingPathComponent("Elsewhere.md"))
        try await setup.session.lockNote("Public.md")
        #expect(filesContaining(secret, below: setup.history).isEmpty)
        #expect(files(setup).allSatisfy { $0.hasSuffix(".json.n62lock") })
    }
}
