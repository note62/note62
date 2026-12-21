import AgentKit
import Foundation
import LockKit
import MarkdownKit
import Testing
import VaultKit

@testable import SharedUI

private let moment = Date(timeIntervalSince1970: 1_797_198_300)
private let utc = TimeZone(identifier: "UTC") ?? .gmt

/// Where a saved conversation goes (docs/08): the folder of the settings of the vault, `Inbox/Agent` by default.
@MainActor @Suite struct AgentOutputFolderTests {
    private func read(_ folder: TempFolder, _ path: String) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func theDefaultIsAgentInTheInboxFolder() async throws {
        let folder = try TempFolder()
        try folder.write("Prijate/a.md")
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(session.defaultAgentOutputFolder == "Inbox/Agent")
        #expect(session.agentOutputFolder(setting: nil) == "Inbox/Agent")
        #expect(session.agentOutputFolder(setting: "  ") == "Inbox/Agent")
        try session.vault.setFolderRole(.inbox, to: "Prijate")
        #expect(session.defaultAgentOutputFolder == "Prijate/Agent")
        #expect(VaultSession.defaultAgentOutputFolder(in: session.vault) == "Prijate/Agent")
    }

    @Test func aFolderOfTheSettingsIsUsedAndCreated() async throws {
        let folder = try TempFolder()
        try folder.write("Garden.md")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let note = try await session.saveAgentOutput(name: "chat-x", text: "# One\n", folder: "/Work//Bots/Agent/")
        #expect(note.path == "Work/Bots/Agent/chat-x.md")
        #expect(try withoutNewID(read(folder, note.path)) == "# One\n")
        let second = try await session.saveAgentOutput(name: "chat-x", text: "# Two\n", folder: "Work/Bots/Agent")
        #expect(second.path == "Work/Bots/Agent/chat-x 2.md")
        #expect(try withoutNewID(read(folder, note.path)) == "# One\n")
        #expect(!folder.exists("Inbox"))
    }

    @Test func anExcludedFolderIsRefusedAndNothingIsWritten() async throws {
        let folder = try TempFolder()
        try folder.write("Private/a.md")
        let session = try await makeSession(folder)
        defer { session.stop() }
        for target in ["Private", "private/Agent", "Private/Deep/Agent"] {
            var failure: AgentOutputError?
            do {
                try await session.saveAgentOutput(name: "x", text: "t", folder: target, excludedFolders: ["Private"])
            } catch {
                failure = error as? AgentOutputError
            }
            guard case .excludedFolder = failure else {
                Issue.record("\(target): \(String(describing: failure))")
                continue
            }
        }
        #expect(!folder.exists("Private/Agent") && !folder.exists("Private/Deep") && !folder.exists("private/Agent"))
    }

    @Test func aFolderThatIsNotAPathOfTheVaultIsRefused() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        for target in ["..", "a/../b", "./x", "Notes/./x", ".note62/Agent", ".trash"] {
            var failure: AgentOutputError?
            do {
                try await session.saveAgentOutput(name: "x", text: "t", folder: target)
            } catch {
                failure = error as? AgentOutputError
            }
            guard case .invalidFolder = failure else {
                Issue.record("\(target): \(String(describing: failure))")
                continue
            }
        }
        #expect(!folder.exists("b") && !folder.exists("x") && !folder.exists("Notes") && !folder.exists("Inbox"))
    }

    @Test func aFileInTheWayIsNeverReplaced() async throws {
        let folder = try TempFolder()
        try folder.write("Taken", "keep me")
        let session = try await makeSession(folder)
        defer { session.stop() }
        await #expect(throws: QuickCaptureError.self) {
            try await session.saveAgentOutput(name: "x", text: "t", folder: "Taken/Agent")
        }
        #expect(try read(folder, "Taken") == "keep me")
    }

    @Test func aProtectedFolderWithoutKeysRefusesPlainText() async throws {
        let folder = try TempFolder()
        try folder.write("Secret/a.md")
        try LockedFolderStorage(vaultRoot: folder.url).mark("Secret")
        let session = try await makeSession(folder)
        defer { session.stop() }
        await #expect(throws: QuickCaptureError.locked) {
            try await session.saveAgentOutput(name: "x", text: "tajne-slovo", folder: "Secret/Agent")
        }
        #expect(!folder.exists("Secret/Agent"))
    }

    @Test func aProtectedFolderGetsAnEncryptedNote() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        let note = try await session.saveAgentOutput(
            name: "chat-x", text: "tajne-slovo-konverzace\n", folder: "Private/Agent")
        #expect(note.path == "Private/Agent/chat-x.md.n62lock")
        let bytes = try fileBytes(folder, note.path)
        #expect(!bytes.isEmpty && !dataContains(bytes, "tajne-slovo-konverzace"))
        #expect(!folder.exists("Private/Agent/chat-x.md"))
    }
}

/// The folder in the settings of a vault, and the conversation of the panel saved to it.
@MainActor @Suite struct AgentOutputSettingsTests {
    @Test func theFolderIsKeptPerVaultAndResetsToTheDefault() {
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        let (one, two) = (UUID(), UUID())
        #expect(settings.settings(for: one).outputFolder == nil)
        #expect(settings.setOutputFolder("/Work//Bots/", for: one))
        #expect(settings.settings(for: one).outputFolder == "Work/Bots")
        #expect(settings.settings(for: two).outputFolder == nil)
        #expect(!settings.setOutputFolder("../x", for: one))
        #expect(settings.settings(for: one).outputFolder == "Work/Bots")
        #expect(settings.setOutputFolder("  ", for: one))
        #expect(settings.settings(for: one).outputFolder == nil)
    }

    @Test func theFolderIsStoredAndOldSettingsHaveNone() throws {
        var settings = AgentSettings()
        settings.outputFolder = "Work/Bots"
        let decoded = try JSONDecoder().decode(AgentSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.outputFolder == "Work/Bots")
        let old = try JSONDecoder().decode(AgentSettings.self, from: Data("{}".utf8))
        #expect(old.outputFolder == nil)
        let blank = try JSONDecoder().decode(AgentSettings.self, from: Data(#"{"outputFolder":"  "}"#.utf8))
        #expect(blank.outputFolder == nil)
    }

    private func panel(_ session: VaultSession, _ settings: AgentSettingsModel) -> AgentPanelModel {
        let panel = AgentPanelModel(
            session: session, settings: settings, acpLauncher: { _, _ in throw ACPError.launchFailed("not used") },
            isSandboxed: false, mcpServers: { _ in [] })
        panel.append(.user(text: "Hello\n> [!note] x", note: nil, selectionCharacters: nil))
        panel.append(.assistant(text: "Hi"))
        return panel
    }

    @Test func theConversationGoesToTheFolderOfTheVaultSettings() async throws {
        let folder = try TempFolder()
        try folder.write("Garden.md")
        let session = try await makeSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        let panel = panel(session, settings)
        defer {
            panel.shutdown()
            session.stop()
        }
        let first = try #require(try await panel.saveConversation(to: session, at: moment, timeZone: utc))
        #expect(first.path.hasPrefix("Inbox/Agent/chat-"))
        settings.setOutputFolder("Work/Bots", for: session.vault.id)
        let second = try #require(try await panel.saveConversation(to: session, at: moment, timeZone: utc))
        #expect(second.path.hasPrefix("Work/Bots/chat-") && second.path.hasSuffix("-2026-12-13-2145.md"))
        let text = try String(contentsOf: folder.url.appendingPathComponent(second.path), encoding: .utf8)
        let document = MarkdownDocument(text)
        #expect(document.frontmatter?.entries.map(\.key) == ["note62-id", "type", "agent", "created"])
        #expect(document.callouts.map(\.canonicalType) == ["you", "agent"])
        #expect(text.contains("> > \\[!note] x"))
        // The folder is excluded for the agent afterwards: nothing more is written.
        settings.updateSettings(for: session.vault.id) { $0.excludedFolders = ["Work"] }
        await #expect(throws: AgentOutputError.excludedFolder("Work/Bots")) {
            try await panel.saveConversation(to: session, at: moment, timeZone: utc)
        }
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: folder.url.appendingPathComponent("Work/Bots").path)
                .count == 1)
    }

    @Test func aConversationWithoutMessagesSavesNothing() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        let empty = AgentPanelModel(
            session: session, settings: settings, acpLauncher: { _, _ in throw ACPError.launchFailed("not used") },
            isSandboxed: false, mcpServers: { _ in [] })
        defer {
            empty.shutdown()
            session.stop()
        }
        #expect(try await empty.saveConversation(to: session, at: moment, timeZone: utc) == nil)
        #expect(!folder.exists("Inbox"))
    }
}
