import Foundation
import Testing

@testable import VaultKit

/// Which journals are closed to agents (ADR 0015, "Agents").
@Suite struct JournalAgentAccessTests {
    private final class Env {
        let root: URL
        let vault: Vault
        var store: JournalStore { JournalStore(vault: vault) }

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("journals-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            vault = try Vault.open(at: root)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func write(_ path: String, _ text: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
    }

    @Test func aVaultWithoutJournalsIsOpen() throws {
        let env = try Env()
        let access = JournalAgentAccess(vault: env.vault)
        #expect(access.closed() == .init(folders: [], isWholeVault: false))
        #expect(!access.isClosed("Trip/2026-12-29.md"))
    }

    @Test func aJournalIsClosedUntilItsSwitchIsOn() throws {
        let env = try Env()
        try env.store.create(JournalSettings(path: "Trip"), forbidding: [])
        let access = JournalAgentAccess(vault: env.vault)
        #expect(access.isClosed("Trip"))
        #expect(access.isClosed("trip/2026-12-29.md"))
        #expect(access.isClosed("Trip/attachments/photo.png"))
        #expect(!access.isClosed("Trip2/a.md"))
        #expect(!access.isClosed("Notes/Trip/a.md"))
        // The same value sees both changes: an agent that runs holds one for a long time.
        try env.store.save(JournalSettings(path: "Trip", agents: true))
        #expect(!access.isClosed("Trip/2026-12-29.md"))
        try env.store.save(JournalSettings(path: "Trip", agents: false))
        #expect(access.isClosed("Trip/2026-12-29.md"))
    }

    @Test func aProtectedJournalIsClosedWhateverItsSwitchSays() throws {
        let env = try Env()
        try env.store.create(JournalSettings(path: "Trip", agents: true), forbidding: [])
        try env.store.create(JournalSettings(path: "Own/Diary", agents: true), forbidding: [])
        let access = JournalAgentAccess(vault: env.vault)
        #expect(access.closed().folders.isEmpty)
        try env.write(".note62/locked-folders/a.json", #"{"version":1,"path":"trip"}"#)
        #expect(access.closed().folders == ["Trip"])
        // Protected with the folder above it.
        try env.write(".note62/locked-folders/b.json", #"{"version":1,"path":"Own"}"#)
        #expect(access.closed().folders == ["Own/Diary", "Trip"])
    }

    @Test(arguments: ["not json", "{}", #"{"path":""}"#])
    func aMarkOfAProtectedFolderThatCannotBeReadClosesEveryJournal(mark: String) throws {
        let env = try Env()
        try env.store.create(JournalSettings(path: "Trip", agents: true), forbidding: [])
        try env.write(".note62/locked-folders/a.json", mark)
        let closed = JournalAgentAccess(vault: env.vault).closed()
        #expect(closed == .init(folders: ["Trip"], isWholeVault: false))
        #expect(!closed.contains("Notes/a.md"))
    }

    @Test(arguments: ["not json", #"{"version":2,"path":"Trip","agents":true}"#])
    func aMarkOfAJournalThatCannotBeReadClosesTheVault(mark: String) throws {
        let env = try Env()
        try env.store.create(JournalSettings(path: "Trip", agents: true), forbidding: [])
        let access = JournalAgentAccess(vault: env.vault)
        #expect(!access.isClosed("Notes/a.md"))
        let file = ".note62/journals/" + JournalStore.identifier(for: "Trip") + ".json"
        try env.write(file, mark)
        #expect(access.closed().isWholeVault)
        #expect(access.isClosed("Notes/a.md"))
        try FileManager.default.removeItem(at: env.root.appendingPathComponent(file))
        #expect(!access.isClosed("Notes/a.md"))
    }

    /// What was read is kept only while the files are as they were, also when one is rewritten in place.
    @Test func aRememberedAnswerEndsWithAChangeOfAFile() async throws {
        let env = try Env()
        try env.store.create(JournalSettings(path: "Trip", agents: true), forbidding: [])
        let access = JournalAgentAccess(vault: env.vault)
        // Older than the time in which nothing is remembered.
        try await Task.sleep(for: .milliseconds(2_200))
        #expect(!access.isClosed("Trip/a.md"))
        #expect(!access.isClosed("Trip/a.md"))
        let url = env.root.appendingPathComponent(
            ".note62/journals/" + JournalStore.identifier(for: "Trip") + ".json")
        let text = try String(contentsOf: url, encoding: .utf8)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(text.replacingOccurrences(of: "true", with: "false").utf8))
        try handle.close()
        #expect(access.isClosed("Trip/a.md"))
    }
}
