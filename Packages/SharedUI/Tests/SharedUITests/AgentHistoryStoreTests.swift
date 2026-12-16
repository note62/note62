import AgentKit
import Foundation
@_spi(Testing) import LockKit
import Testing

@testable import SharedUI

/// The files of the history (docs/08, "Historie konverzací"): atomic, private, resilient, encrypted without a password.
extension AgentHistoryStore {
    func writePlain(_ record: ConversationRecord) throws {
        try writePlain(record, evidence: ConversationEvidence(), started: [])
    }
}

@Suite struct AgentHistoryStoreTests {
    let marker = "pomeranc-v-lednici"

    func makeStore() throws -> (AgentHistoryStore, TempFolder) {
        let folder = try TempFolder()
        return (AgentHistoryStore(directory: folder.url.appendingPathComponent("history.noindex")), folder)
    }

    func record(
        _ id: UUID = UUID(), title: String = "Hello", text: String? = nil,
        updated: Date = Date(timeIntervalSince1970: 1_800_000_000)
    ) -> ConversationRecord {
        ConversationRecord(
            id: id, createdAt: updated, updatedAt: updated, title: title,
            agent: StoredAgent(backend: "api", provider: "anthropic", acpID: nil, name: "Claude"),
            excludedFolders: [], acpSessionID: nil,
            entries: [
                Lossy(.user(text: text ?? title, note: nil, selectionCharacters: nil)),
                Lossy(.assistant(text: text ?? "Answer")),
            ])
    }

    func lockKey() throws -> (LockPublicKey, UnlockedKey) {
        let created = try LockKeyFile.create(
            password: "pw", suite: .classical,
            kdf: KDFParameters.argon2id(timeCost: 1, memoryKiB: 8, parallelism: 1, salt: Data(repeating: 7, count: 16)),
            policy: .testing)
        let key = try created.file.unlock(password: "pw", policy: .testing)
        return (key.publicKey, key)
    }

    @Test func aConversationIsWrittenAndReadBack() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let saved = record(title: "Plan the garden")
        try store.writePlain(saved)
        #expect(try store.readPlain(saved.id) == saved)
        guard case .plain(let id, let header?, _)? = store.list().first else {
            Issue.record("expected a plain conversation")
            return
        }
        #expect(id == saved.id)
        #expect(header.title == "Plan the garden")
        #expect(header.agent?.name == "Claude")
    }

    @Test func theFilesAreForTheUserOnlyAndOutOfTheBackups() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let saved = record()
        try store.writePlain(saved)
        let file = store.directory.appendingPathComponent(saved.id.uuidString + ".json")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let folderMode =
            try FileManager.default.attributesOfItem(atPath: store.directory.path)[.posixPermissions] as? Int
        #expect(folderMode == 0o700)
        let values = try store.directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
        // Spotlight skips folders named `*.noindex`.
        #expect(store.directory.lastPathComponent.hasSuffix(".noindex"))
    }

    @Test func theFolderIsAppSupportOutsideTheVault() {
        let vault = UUID()
        let url = AgentHistoryStore.directory(vault: vault, applicationSupport: URL(fileURLWithPath: "/tmp/support"))
        #expect(url.path == "/tmp/support/Note62/\(vault.uuidString.lowercased())/agent-history.noindex")
    }

    @Test func aWriteLeavesNoTemporaryFile() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let saved = record()
        for _ in 0..<3 { try store.writePlain(saved) }
        let names = try FileManager.default.contentsOfDirectory(atPath: store.directory.path).sorted()
        #expect(names == [saved.id.uuidString + ".json", saved.id.uuidString + ".meta"].sorted())
    }

    @Test func aDamagedOrNewerFileDoesNotBreakTheList() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let good = record(title: "Good")
        try store.writePlain(good)
        try store.prepare()
        let garbage = UUID()
        try Data("{ not json".utf8).write(to: store.directory.appendingPathComponent("\(garbage).json"))
        let newer = UUID()
        let future = Data(
            """
            {"version":99,"id":"\(newer)","updatedAt":"2030-01-01T00:00:00Z","title":"Future","entries":[]}
            """.utf8)
        try future.write(to: store.directory.appendingPathComponent("\(newer).json"))
        try Data("x".utf8).write(to: store.directory.appendingPathComponent("not-a-conversation.json"))

        let items = store.list()
        let readable = items.compactMap { item -> String? in
            if case .plain(_, let header?, _) = item { header.title } else { nil }
        }
        #expect(readable == ["Good"])
        // The others are listed as files that cannot be read (they are sealed or removed by the rules of the lock), never thrown.
        #expect(items.count == 3)
        #expect(throws: AgentHistoryStore.StoreError.unreadable) { try store.readPlain(garbage) }
        #expect(throws: AgentHistoryStore.StoreError.unreadable) { try store.readPlain(newer) }
        // The newer file is left as it is.
        #expect(try Data(contentsOf: store.directory.appendingPathComponent("\(newer).json")) == future)
    }

    @Test func aDamagedEntryDoesNotTakeTheConversationWithIt() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let saved = record()
        try store.writePlain(saved)
        let url = store.directory.appendingPathComponent(saved.id.uuidString + ".json")
        var text = try String(contentsOf: url, encoding: .utf8)
        text = text.replacingOccurrences(of: "\"assistant\"", with: "\"somethingNew\"")
        try Data(text.utf8).write(to: url)
        let read = try store.readPlain(saved.id)
        #expect(read.entries.compactMap(\.value).count == 1)
    }

    @Test func sealingEncryptsWithThePublicKeyAndLeavesNoReadableText() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let (publicKey, key) = try lockKey()
        let saved = record(title: "Secret plans", text: marker)
        try store.writePlain(saved)
        #expect(!filesContaining(marker, below: store.directory).isEmpty)

        try store.seal(saved.id, key: publicKey)

        #expect(filesContaining(marker, below: store.directory).isEmpty)
        #expect(filesContaining("Secret plans", below: store.directory).isEmpty)
        let names = try FileManager.default.contentsOfDirectory(atPath: store.directory.path).sorted()
        #expect(names == [saved.id.uuidString + ".json.n62lock", saved.id.uuidString + ".meta"].sorted())
        guard case .locked(let id, _)? = store.list().first else {
            Issue.record("expected a locked conversation")
            return
        }
        #expect(id == saved.id)
        // Only the private key opens it.
        let opened = try key.decrypt(try store.readLocked(saved.id))
        #expect(try AgentHistoryStore.record(from: opened, id: saved.id) == saved)
    }

    @Test func anEncryptedConversationIsWrittenEncryptedAndTheOldPlainFileGoes() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let (publicKey, _) = try lockKey()
        let id = UUID()
        try store.writePlain(record(id, text: marker))
        try store.writeLocked(record(id, text: marker + " newer"), key: publicKey)
        #expect(filesContaining(marker, below: store.directory).isEmpty)
        #expect(store.list().count == 1)
    }

    @Test func aPlainFileNextToAnEncryptedOneIsRemoved() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let (publicKey, _) = try lockKey()
        let id = UUID()
        try store.writeLocked(record(id, text: "x"), key: publicKey)
        // What an interrupted sealing leaves.
        try Data(marker.utf8).write(to: store.directory.appendingPathComponent("\(id).json"))
        _ = store.list()
        #expect(filesContaining(marker, below: store.directory).isEmpty)
    }

    @Test func aFileThatCannotBeReadIsSealedAsItIs() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let (publicKey, key) = try lockKey()
        try store.prepare()
        let id = UUID()
        try Data("{\"version\":99,\"text\":\"\(marker)\"}".utf8)
            .write(to: store.directory.appendingPathComponent("\(id).json"))
        try store.seal(id, key: publicKey)
        #expect(filesContaining(marker, below: store.directory).isEmpty)
        #expect(dataContains(try key.decrypt(try store.readLocked(id)), marker))
    }

    @Test func purgeRemovesWhatIsOlderAndKeepsTheOpenOne() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let now = Date()
        let old = record(title: "Old", updated: now.addingTimeInterval(-100 * 86_400))
        let older = record(title: "Older", updated: now.addingTimeInterval(-200 * 86_400))
        let recent = record(title: "Recent", updated: now.addingTimeInterval(-86_400))
        for item in [old, older, recent] { try store.writePlain(item) }
        let removed = store.purge(before: now.addingTimeInterval(-90 * 86_400), keeping: [older.id])
        #expect(removed == 1)
        let ids = Set(
            store.list().compactMap { item -> UUID? in if case .plain(let id, _, _) = item { id } else { nil } })
        #expect(ids == [older.id, recent.id])
    }

    @Test func deleteRemovesBothFormsAndTheText() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let (publicKey, _) = try lockKey()
        let plain = record(text: marker)
        let locked = record(text: marker)
        try store.writePlain(plain)
        try store.writeLocked(locked, key: publicKey)
        store.delete(plain.id)
        #expect(store.list().count == 1)
        store.deleteAll()
        #expect(store.list().isEmpty)
        #expect(filesContaining(marker, below: store.directory).isEmpty)
    }

    @Test func aHugeConversationLosesItsOldestEntries() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        var big = record()
        let chunk = String(repeating: "x", count: 1_000_000)
        big.entries = (0..<12).map { Lossy(.assistant(text: "\($0)" + chunk)) }
        try store.writePlain(big)
        let read = try store.readPlain(big.id)
        #expect(read.entries.count < 12)
        #expect(read.entries.last?.value == big.entries.last?.value)
    }

    @Test func theListReadsTheHeadersAndNotTheConversations() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let saved = record(title: "Plan the garden")
        var evidence = ConversationEvidence()
        evidence.add("Garden.md")
        try store.writePlain(saved, evidence: evidence, started: ["abc"])
        // The conversation itself is damaged: the list does not look at it.
        try Data("{ broken".utf8).write(to: store.directory.appendingPathComponent(saved.id.uuidString + ".json"))
        guard case .plain(_, let header?, _)? = store.list().first else {
            Issue.record("expected the header")
            return
        }
        #expect(header.title == "Plan the garden")
        #expect(header.evidence?.paths == ["Garden.md"])
        #expect(header.started == ["abc"])
        #expect(throws: AgentHistoryStore.StoreError.unreadable) { try store.readPlain(saved.id) }
    }

    @Test func aConversationWithoutAHeaderGetsOneThatHoldsAnyNote() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let saved = record(title: "Plan")
        try store.writePlain(saved)
        try FileManager.default.removeItem(at: store.directory.appendingPathComponent(saved.id.uuidString + ".meta"))
        guard case .plain(_, let header?, _)? = store.list().first else {
            Issue.record("expected a header made from the conversation")
            return
        }
        #expect(header.title == "Plan")
        #expect(header.evidence?.isOpenEnded == true)
    }

    @Test func theHeaderOfAnEncryptedConversationHoldsOnlyTheDate() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let (publicKey, _) = try lockKey()
        let saved = record(title: "Secret plans", text: marker)
        var evidence = ConversationEvidence()
        evidence.add("Diary.md")
        try store.writePlain(saved, evidence: evidence, started: ["abc"])
        try store.seal(saved.id, key: publicKey)
        for name in try FileManager.default.contentsOfDirectory(atPath: store.directory.path) {
            let bytes = try Data(contentsOf: store.directory.appendingPathComponent(name))
            #expect(!dataContains(bytes, "Secret plans"), "\(name)")
            #expect(!dataContains(bytes, "Diary"), "\(name)")
            #expect(!dataContains(bytes, marker), "\(name)")
        }
        // Sealing does not make it newer.
        guard case .locked(_, let date)? = store.list().first else {
            Issue.record("expected an encrypted conversation")
            return
        }
        #expect(date == saved.updatedAt)
    }

    @Test func anOldEncryptedConversationIsStillPurgedOnTime() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let (publicKey, _) = try lockKey()
        let now = Date()
        let old = record(title: "Old", updated: now.addingTimeInterval(-100 * 86_400))
        try store.writePlain(old)
        try store.seal(old.id, key: publicKey)
        #expect(store.purge(before: now.addingTimeInterval(-90 * 86_400)) == 1)
        #expect(store.list().isEmpty)
    }

    @Test func aTemporaryFileLeftByACrashGoesButOneBeingWrittenStays() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        try store.prepare()
        let stray = store.directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        let fresh = store.directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        try Data(marker.utf8).write(to: stray)
        try Data("another write".utf8).write(to: fresh)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-120)], ofItemAtPath: stray.path)
        store.removeStrayTemporaryFiles()
        #expect(filesContaining(marker, below: store.directory).isEmpty)
        // The file of a write that is under way (perhaps of another window) is not touched.
        #expect(FileManager.default.fileExists(atPath: fresh.path))
    }

    @Test func aTemporaryFileLeftAloneForBeingYoungGoesWhenItIsOldEnough() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        try store.prepare()
        let young = store.directory.appendingPathComponent(".\(UUID().uuidString).tmp")
        try Data(marker.utf8).write(to: young)
        // The time is injected: no waiting for the limit.
        #expect(store.removeStrayTemporaryFiles(olderThan: 30, now: Date()) == 1)
        #expect(FileManager.default.fileExists(atPath: young.path))
        #expect(store.removeStrayTemporaryFiles(olderThan: 30, now: Date().addingTimeInterval(31)) == 0)
        #expect(filesContaining(marker, below: store.directory).isEmpty)
    }

    @Test func aFileOfANewerVersionIsSealedAndNeverDeletedByTheStore() throws {
        let (store, folder) = try makeStore()
        defer { withExtendedLifetime(folder) {} }
        let (publicKey, key) = try lockKey()
        try store.prepare()
        let id = UUID()
        let future = Data("{\"version\":99,\"text\":\"\(marker)\"}".utf8)
        try future.write(to: store.directory.appendingPathComponent("\(id).json"))
        try store.seal(id, key: publicKey)
        #expect(try key.decrypt(try store.readLocked(id)) == future)
    }

    @Test func whatThePanelMayNotShowIsNotSaved() {
        var step = AgentStep(.readNote, [.protected])
        step.showsInput = true
        step.showsOutput = true
        var card = AgentToolCard(
            id: "1", title: "Read Secret.md", kind: .read, status: .completed, detail: "the secret text",
            paths: ["Secret.md"])
        card.step = step
        card.input = "cat Secret.md"
        let stored = StoredEntry(AgentChatEntry(id: 1, kind: .toolCall(card)))
        guard case .toolCall(let call)? = stored else {
            Issue.record("expected a tool call")
            return
        }
        #expect(call.input == nil)
        #expect(call.detail == nil)
        #expect(call.paths.isEmpty)
        #expect(call.step?.showsInput == false && call.step?.showsOutput == false)
        // Errors and questions for permission can name anything: they are not saved.
        #expect(StoredEntry(AgentChatEntry(id: 2, kind: .failure(.other("path /Users/x/Secret.md")))) == nil)
    }

    @Test func entriesComeBackAsTheyWereSaved() throws {
        var step = AgentStep(.readNote, [.note("Plan")])
        step.showsInput = true
        var card = AgentToolCard(id: "t", title: "", kind: .read, status: .running, detail: nil, paths: ["Plan.md"])
        card.step = step
        card.input = "path: Plan.md"
        let proposal = EditProposal(
            id: UUID(), kind: .edit, path: "Plan.md", summary: "Fix", baseText: "a\n", proposedText: "b\n",
            status: .pending)
        let originals: [AgentChatEntry] = [
            AgentChatEntry(id: 1, kind: .user(text: "Hi", note: "Plan.md", selectionCharacters: 4)),
            AgentChatEntry(id: 2, kind: .assistant(text: "Hello")),
            AgentChatEntry(id: 3, kind: .toolCall(card)),
            AgentChatEntry(id: 4, kind: .proposal(proposal, problem: nil, isBusy: false)),
            AgentChatEntry(id: 5, kind: .notice(.switchedTo("Codex"))),
            AgentChatEntry(id: 6, kind: .plan([AgentPlanItem(content: "Read", status: .inProgress)])),
        ]
        let data = try JSONEncoder().encode(originals.compactMap(StoredEntry.init))
        let back = try JSONDecoder().decode([StoredEntry].self, from: data)
        let restored = back.map(AgentChatEntry.Kind.restored)
        #expect(restored[0].kind == .user(text: "Hi", note: "Plan.md", selectionCharacters: 4))
        #expect(restored[1].kind == .assistant(text: "Hello"))
        guard case .toolCall(let call) = restored[2].kind else {
            Issue.record("expected a tool call")
            return
        }
        // A call that was running when the conversation was saved is interrupted now.
        #expect(call.status == .interrupted)
        #expect(call.step == card.step)
        #expect(call.input == "path: Plan.md")
        guard case .proposal(let proposalBack, _, _) = restored[3].kind else {
            Issue.record("expected a proposal")
            return
        }
        // It belongs to no store any more: it cannot wait for an approval.
        #expect(proposalBack.status == .rejected)
        #expect(proposalBack.proposedText == "b\n")
        #expect(restored[4].kind == .notice(.switchedTo("Codex")))
    }

    @Test func theFailureAndTheExitCodeComeBackWithTheCard() throws {
        var card = AgentToolCard(id: "t", title: "", kind: .execute, status: .failed, detail: nil, paths: [])
        card.step = AgentStep(.runCommand, [.program("ls")])
        card.failure = .notFound
        card.exitCode = 2
        let data = try JSONEncoder().encode(StoredEntry(AgentChatEntry(id: 1, kind: .toolCall(card))))
        let back = try JSONDecoder().decode(StoredEntry.self, from: data)
        guard case .toolCall(let restored) = AgentChatEntry.Kind.restored(back).kind else {
            Issue.record("expected a tool call")
            return
        }
        #expect(restored.failure == .notFound)
        #expect(restored.exitCode == 2)
        // A call that did not fail keeps no category; the exit code stays.
        card.status = .completed
        let completed = StoredEntry(AgentChatEntry(id: 2, kind: .toolCall(card)))
        guard case .toolCall(let call)? = completed else {
            Issue.record("expected a tool call")
            return
        }
        #expect(call.failure == nil)
        #expect(call.exitCode == 2)
    }

    @Test func aRecordWithoutTheNewFieldsStillReads() throws {
        let json = """
            {"toolCall":{"_0":{"id":"t","kind":"read","status":"failed","paths":[]}}}
            """
        let stored = try JSONDecoder().decode(StoredEntry.self, from: Data(json.utf8))
        guard case .toolCall(let call) = stored else {
            Issue.record("expected a tool call")
            return
        }
        #expect(call.failure == nil && call.exitCode == nil)
    }
}
