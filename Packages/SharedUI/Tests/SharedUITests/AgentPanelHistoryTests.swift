import AgentKit
import Foundation
import IntelligenceKit
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// A model of the device that answers with a fixed text.
private struct FixedAnswerModel: OnDeviceModel {
    let answer: String
    var availability: OnDeviceAvailability { .available }

    func respond(instructions: String, prompt: String) -> AsyncThrowingStream<String, any Error> {
        let answer = answer
        return AsyncThrowingStream { continuation in
            continuation.yield(answer)
            continuation.finish()
        }
    }
}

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
        let clock: TestClock
        let protectedPaths: ProtectedBox
    }

    /// The note the "editor" has open.
    @MainActor final class NoteBox {
        var path: String?
        var selection: String?
    }

    /// What the panel believes is protected, when a test wants to move it by hand (as a synchronization would).
    @MainActor final class ProtectedBox {
        var override: Set<String>?
    }

    func setup(
        _ answers: [[ScriptedAgentProvider.Step]], lock: Bool = false, hooks: Bool = true,
        history reusedHistory: URL? = nil, folder reusedFolder: TempFolder? = nil, onDevice: String? = nil,
        withoutKey: Bool = false
    ) async throws -> Setup {
        let folder = try reusedFolder ?? lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        if lock { _ = try await session.locks.setUp(password: "pw", withRecovery: false) }
        let settings = AgentSettingsModel(
            store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore([Self.account: "sk-ant-test-key"]))
        await settings.refreshKey()
        let provider = ScriptedAgentProvider(answers)
        let history =
            reusedHistory
            ?? folder.url.deletingLastPathComponent().appendingPathComponent("history-" + UUID().uuidString)
        let note = NoteBox()
        let clock = TestClock()
        let box = ProtectedBox()
        var configuration = AgentHistoryConfiguration(session: session, directory: history, now: { clock.now })
        // Without the hook the history learns about protected notes only by looking (a synchronization, the command line).
        if !hooks { configuration.observeProtection = { _ in {} } }
        // The history cannot encrypt anything (the lock of the notes itself works).
        if withoutKey { configuration.publicKey = { nil } }
        let panel = AgentPanelModel(
            vault: session.vault, settings: settings, indexProvider: { [weak session] in session?.index },
            context: {
                AgentComposerContext(
                    note: note.path,
                    selection: note.selection.flatMap { text in note.path.map { .init(path: $0, text: text) } })
            },
            providerFactory: { _, _ in provider }, onDevice: FixedAnswerModel(answer: onDevice ?? "Done."),
            protectedPaths: { [weak session] in box.override ?? session?.protectedPaths ?? [] },
            history: configuration)
        return Setup(
            folder: folder, history: history, session: session, settings: settings, provider: provider, panel: panel,
            note: note, clock: clock, protectedPaths: box)
    }

    func finish(_ setup: Setup) {
        setup.panel.shutdown()
        setup.session.stop()
        try? FileManager.default.removeItem(at: setup.history)
        withExtendedLifetime(setup.folder) {}
    }

    func ask(_ setup: Setup, _ text: String) async -> Bool {
        setup.panel.draft = text
        setup.panel.send()
        let done = await eventually { !setup.panel.isRunning }
        setup.panel.saveHistoryNow()
        return done
    }

    func files(_ setup: Setup) -> [String] {
        setup.panel.flushHistory()
        return ((try? FileManager.default.contentsOfDirectory(atPath: setup.history.path)) ?? []).sorted()
            .filter { $0.hasSuffix(".json") || $0.hasSuffix(".json.n62lock") }
    }

    func store(_ setup: Setup) -> AgentHistoryStore { AgentHistoryStore(directory: setup.history) }

    func firstHeader(_ setup: Setup) throws -> ConversationHeader {
        setup.panel.flushHistory()
        guard case .plain(_, let header?, _)? = store(setup).list().first else {
            throw TestFailure("expected a plain conversation")
        }
        return header
    }

    struct TestFailure: Error { let message: String; init(_ message: String) { self.message = message } }

    func listed(_ setup: Setup) async -> [AgentHistoryItem] {
        setup.panel.flushHistory()
        await setup.panel.refreshHistory()
        return setup.panel.historyItems
    }

    // MARK: Saving and opening

    @Test func aConversationIsSavedAndShownInTheListWhenANewOneStarts() async throws {
        let setup = try await setup([[.text("Hello.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "  Plan the garden  "))
        // The open conversation is not in the list; it is already on disk.
        #expect(await listed(setup).isEmpty)
        #expect(files(setup).count == 1)

        setup.panel.newConversation()
        #expect(setup.panel.entries.isEmpty)
        let items = await listed(setup)
        #expect(items.count == 1)
        guard case .conversation(let title, _)? = items.first?.content else {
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
        let id = try #require(await listed(setup).first?.id)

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

    @Test func openingAConversationDoesNotMakeItNewer() async throws {
        let setup = try await setup([[.text("Hello.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "Question"))
        let saved = try firstHeader(setup).updatedAt
        setup.panel.newConversation()
        setup.clock.advance(30 * 86_400)
        let id = try #require(await listed(setup).first?.id)
        #expect(setup.panel.openConversation(id) == .opened)
        setup.panel.newConversation()
        #expect(try firstHeader(setup).updatedAt == saved)
        #expect(await listed(setup).first?.date == saved)
    }

    /// Quitting the app does not close the window first: what was not written yet is written by `shutdown`.
    @Test func shuttingTheWindowDownWritesWhatWasNotWrittenYet() async throws {
        let setup = try await setup([[.text("Answer.")]])
        defer { finish(setup) }
        setup.panel.draft = "Question"
        setup.panel.send()
        #expect(await eventually { !setup.panel.isRunning })
        setup.panel.shutdown()
        #expect(files(setup).count == 1)
        #expect(!filesContaining("Question", below: setup.history).isEmpty)
    }

    /// The text that streamed in but waits for the next flush is part of what the shutdown saves.
    @Test func shuttingDownSavesTheTextThatWaitsForTheFlush() async throws {
        let setup = try await setup([[.text("Answer.")]])
        defer { finish(setup) }
        setup.panel.draft = "Question"
        setup.panel.send()
        #expect(await eventually { !setup.panel.isRunning })
        setup.panel.pendingText = "the last words"
        setup.panel.shutdown()
        #expect(!filesContaining("the last words", below: setup.history).isEmpty)
    }

    /// A tool of the direct API that finishes is a change of the conversation: it is not restored as interrupted.
    @Test func aToolThatFinishesIsSavedAsFinished() async throws {
        let setup = try await setup([[.text("Hi.")]])
        defer { finish(setup) }
        #expect(await ask(setup, "Hello"))
        setup.panel.handle(.toolCallStarted(name: "list_notes"))
        setup.panel.saveHistoryNow()
        setup.panel.handle(.toolCallFinished(name: "list_notes", isError: false))
        setup.panel.saveHistoryNow()
        let record = try store(setup).readPlain(try firstHeader(setup).id)
        let finished = record.entries.compactMap(\.value).contains {
            if case .tool(_, let isFinished, _, _, _, _) = $0 { isFinished } else { false }
        }
        #expect(finished)
    }

    /// The retention of one window never removes what another window over the same folder has open.
    @Test func aWindowDoesNotPurgeTheConversationAnotherWindowHasOpen() async throws {
        let first = try await setup([[.text("x")]])
        defer { finish(first) }
        let second = try await setup([[.text("y")]], history: first.history, folder: first.folder)
        defer {
            second.panel.shutdown()
            second.session.stop()
        }
        let old = Date().addingTimeInterval(-100 * 86_400)
        let id = UUID()
        let record = ConversationRecord(
            id: id, createdAt: old, updatedAt: old, title: "Open elsewhere",
            agent: StoredAgent(backend: "api", provider: "anthropic", acpID: nil, name: "Claude"),
            excludedFolders: [], acpSessionID: nil,
            entries: [Lossy(.user(text: "Open elsewhere", note: nil, selectionCharacters: nil))])
        try first.panel.historyQueue.sync {
            try store(first).writePlain(record, evidence: ConversationEvidence(), started: [])
        }
        #expect(second.panel.openConversation(id) == .opened)
        await first.panel.refreshHistory()
        #expect(files(first).count == 1)
        // Once the other window leaves it, it goes with the next purge.
        second.panel.newConversation()
        await first.panel.refreshHistory()
        #expect(files(first).isEmpty)
    }

    /// A write that fails (a full disk) leaves the conversation changed, so the next save writes it again.
    @Test func aFailedWriteIsTriedAgain() async throws {
        let setup = try await setup([[.text("Answer.")]])
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: setup.history.path)
            finish(setup)
        }
        #expect(await ask(setup, "Question"))
        setup.panel.append(.assistant(text: "late words"))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: setup.history.path)
        setup.panel.saveHistoryNow()
        #expect(await eventually { setup.panel.conversation?.isDirty == true })
        #expect(filesContaining("late words", below: setup.history).isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: setup.history.path)
        setup.panel.saveHistoryNow()
        #expect(!filesContaining("late words", below: setup.history).isEmpty)
    }

    @Test func aConversationCanBeDeletedOneByOneAndAllAtOnce() async throws {
        let setup = try await setup([[.text("A.")], [.text("B.")], [.text("C.")]])
        defer { finish(setup) }
        for question in ["one", "two", "three"] {
            #expect(await ask(setup, question))
            setup.panel.newConversation()
        }
        #expect(await listed(setup).count == 3)
        let first = try #require(setup.panel.historyItems.first?.id)
        setup.panel.deleteConversation(first)
        #expect(setup.panel.historyItems.count == 2)
        #expect(files(setup).count == 2)
        setup.panel.deleteAllConversations()
        #expect(setup.panel.historyItems.isEmpty)
        #expect(files(setup).isEmpty)
    }

    @Test func deletingIsAvailableForAStoredConversationEvenWhenTheListIsEmpty() async throws {
        let setup = try await setup([[.text("A.")]])
        defer { finish(setup) }
        #expect(!setup.panel.canDeleteHistory)
        #expect(await ask(setup, "one"))
        // The open conversation is on the disk, though the list (which leaves it out) is empty.
        #expect(setup.panel.historyItems.isEmpty)
        #expect(files(setup).count == 1)
        #expect(setup.panel.canDeleteHistory)
        setup.panel.deleteAllConversations()
        #expect(files(setup).isEmpty)
        #expect(!setup.panel.canDeleteHistory)
    }

    @Test func aTemporaryFileTooYoungToRemoveIsRemovedLaterWithoutAnotherChange() async throws {
        let setup = try await setup([[.text("A.")]])
        defer { finish(setup) }
        let store = store(setup)
        let stray = setup.history.appendingPathComponent(".\(UUID().uuidString).tmp")
        try Data("readable".utf8).write(to: stray)
        // A short age and delay stand for the 30 s of a real run.
        setup.panel.strayCleanup.configure(age: 0.2, delay: 0.25)
        setup.panel.cleanStrayTemporaryFiles(store)
        #expect(FileManager.default.fileExists(atPath: stray.path))
        let deadline = Date().addingTimeInterval(10)
        while FileManager.default.fileExists(atPath: stray.path), Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!FileManager.default.fileExists(atPath: stray.path))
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
        #expect(await listed(setup).count == 1)
        #expect(setup.panel.openConversation(UUID()) == .unavailable)
    }

    // MARK: Retention

    @Test func oldConversationsAreDeletedAfterTheTimeOfTheSettings() async throws {
        let setup = try await setup([])
        defer { finish(setup) }
        let store = store(setup)
        let old = Date().addingTimeInterval(-100 * 86_400)
        let fresh = Date().addingTimeInterval(-10 * 86_400)
        func record(_ title: String, _ date: Date) -> ConversationRecord {
            ConversationRecord(
                id: UUID(), createdAt: date, updatedAt: date, title: title,
                agent: StoredAgent(backend: "api", provider: "anthropic", acpID: nil, name: "Claude"),
                excludedFolders: [], acpSessionID: nil,
                entries: [Lossy(.user(text: title, note: nil, selectionCharacters: nil))])
        }
        func put(_ title: String, _ date: Date) throws {
            // Like everything the history does with its files, on its queue: a read of the list that runs in the background
            // never sees half of the two files.
            let item = record(title, date)
            try setup.panel.historyQueue.sync {
                try store.writePlain(item, evidence: ConversationEvidence(), started: [])
            }
        }
        try put("old", old)
        try put("fresh", fresh)
        // The default is 90 days.
        #expect(setup.settings.settings(for: setup.session.vault.id).historyRetentionDays == 90)
        #expect(await listed(setup).count == 1)

        // "Never" keeps everything.
        try put("old again", old)
        setup.settings.setHistoryRetention(days: 0, for: setup.session.vault.id)
        setup.panel.applySettings()
        #expect(await listed(setup).count == 2)
        // A shorter time takes the next one.
        setup.settings.setHistoryRetention(days: 7, for: setup.session.vault.id)
        setup.panel.applySettings()
        #expect(await listed(setup).isEmpty)
    }

    /// A read of the list that was queued before the person changed the time purges with the time of now, not the old one
    /// (the queue is held back so the order is certain, not a matter of timing).
    @Test func aReadQueuedBeforeTheRetentionChangedDoesNotPurgeWithTheOldTime() async throws {
        let setup = try await setup([])
        defer { finish(setup) }
        let old = Date().addingTimeInterval(-100 * 86_400)
        let gate = DispatchSemaphore(value: 0)
        setup.panel.historyQueue.async { gate.wait() }
        // This read starts with the default of 90 days and waits behind the gate.
        let read = Task { await setup.panel.refreshHistory() }
        await Task.yield()
        try store(setup).writePlain(
            ConversationRecord(
                id: UUID(), createdAt: old, updatedAt: old, title: "kept",
                agent: StoredAgent(backend: "api", provider: "anthropic", acpID: nil, name: "Claude"),
                excludedFolders: [], acpSessionID: nil,
                entries: [Lossy(.user(text: "kept", note: nil, selectionCharacters: nil))]),
            evidence: ConversationEvidence(), started: [])
        setup.settings.setHistoryRetention(days: 0, for: setup.session.vault.id)
        setup.panel.applySettings()
        gate.signal()
        await read.value
        #expect(files(setup).count == 1)
    }

    // MARK: What the conversation holds

    @Test func theNotesThatEnteredTheConversationAreRecorded() async throws {
        let setup = try await setup([
            [.tool(name: "read_note", input: .object(["path": .string("Public.md")]))], [.text("Done.")],
        ])
        defer { finish(setup) }
        setup.note.path = "Private/One.md"
        #expect(await ask(setup, "Look"))
        let evidence = try #require(try firstHeader(setup).evidence)
        #expect(evidence.paths == ["Private/One.md", "Public.md"])
        #expect(!evidence.isOpenEnded)
    }

    /// The rules of the vault (AGENTS.md) are in the system prompt, so a conversation holds their text: locking the
    /// file later has to seal the saved conversation.
    @Test func theRulesOfTheVaultAreEvidenceOfTheConversation() async throws {
        let folder = try lockNotesFolder()
        try folder.write("AGENTS.md", "Write short notes.\n")
        let setup = try await setup([[.text("Done.")]], folder: folder)
        defer { finish(setup) }
        #expect(await ask(setup, "Hello"))
        let evidence = try #require(try firstHeader(setup).evidence)
        #expect(evidence.paths == ["AGENTS.md"])
    }

    /// Docs/16: the text of a protected note never goes to the agent: not as the open note, not as the selection, not
    /// through a tool, not through a search.
    @Test func aProtectedNoteNeverEntersTheConversation() async throws {
        let setup = try await setup(
            [
                [
                    .tool(name: "read_note", input: .object(["path": .string("Secret.md")])),
                    .tool(name: "read_note", input: .object(["path": .string("Secret.md.n62lock")])),
                    .tool(name: "search_notes", input: .object(["query": .string("wifi")])),
                ], [.text("Nothing found.")],
            ], lock: true)
        defer { finish(setup) }
        try await setup.session.lockNote("Secret.md")
        #expect(
            FileManager.default.fileExists(atPath: setup.folder.url.appendingPathComponent("Secret.md.n62lock").path))
        // The note that is open in the editor, and the selection in it, name the protected note as it is on the disk.
        setup.note.path = "Secret.md.n62lock"
        setup.note.selection = secret
        setup.panel.refreshContext()
        #expect(setup.panel.attachedContext.currentNote == nil)
        #expect(setup.panel.attachedContext.selection == nil)

        #expect(await ask(setup, "What is in the note?"))
        let sent = setup.provider.requests.flatMap(\.messages).map(\.text).joined()
        #expect(!sent.contains(secret))
        let evidence = try #require(try firstHeader(setup).evidence)
        #expect(!evidence.paths.contains { $0.contains("Secret") })
        #expect(filesContaining(secret, below: setup.history).isEmpty)
    }

    @Test func aQuickActionOnANoteIsEvidenceAndASealedConversationHoldsNoReadableText() async throws {
        let setup = try await setup([], lock: true, onDevice: "# Secret\n\nTranslated \(secret)\n")
        defer { finish(setup) }
        setup.note.path = "Secret.md"
        setup.panel.runQuickAction(.fixSpelling, on: .note)
        #expect(
            await eventually {
                !setup.panel.isRunning
                    && setup.panel.entries.contains { if case .proposal = $0.kind { true } else { false } }
            })
        let found = try #require(
            setup.panel.entries.compactMap { entry -> EditProposal? in
                if case .proposal(let proposal, _, _) = entry.kind { proposal } else { nil }
            }.first)
        await setup.panel.reject(found.id)
        setup.panel.saveHistoryNow()
        // The file holds the text of the note (the proposal keeps the whole text) and the note is in the evidence.
        #expect(!filesContaining(secret, below: setup.history).isEmpty)
        #expect(try #require(try firstHeader(setup).evidence).paths == ["Secret.md"])

        setup.note.path = nil
        try await setup.session.lockNote("Secret.md")
        #expect(filesContaining(secret, below: setup.history).isEmpty)
        #expect(files(setup).allSatisfy { $0.hasSuffix(".json.n62lock") })
    }
}
