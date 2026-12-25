import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct TemplateSettingsTests {
    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Templates/Daily.md", "- [ ] from the template\\n")
        try folder.write("Forms/Sheet.md", "- [ ] from a form\\n")
        try folder.write("Work.md", "- [ ] real\\n")
        return folder
    }

    private func openTasks(_ session: VaultSession) async throws -> [String] {
        let index = try #require(session.index)
        return try await index.allTasks().map(\.notePath).sorted()
    }

    @Test func tasksOfTemplatesAreLeftOutAlsoAfterTheFolderChanges() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(try await openTasks(session) == ["Forms/Sheet.md", "Work.md"])
        #expect(
            try await session.index?.taskCounts(context: .init(today: .init(year: 2026, month: 12, day: 1)!)).byArea
                == 2)
        try session.setTemplatesFolder("Forms")
        #expect(try await openTasks(session) == ["Templates/Daily.md", "Work.md"])
        #expect(session.templates.map(\.name) == ["Sheet"])
    }

    @Test func theChoicesAreKeptInTheSettingsOfTheVaultBesideItsOtherKeys() async throws {
        let folder = try vaultFolder()
        try folder.write(".note62/settings.json", #"{"ignore": ["x"], "dailyFormat": "YYYY"}"#)
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(session.templateFolderChoices == ["Forms", "Templates"])
        try session.setDailyTemplate("Templates/Daily.md")
        try session.setTemplatesFolder("Forms")
        try session.setTemplatesFolder("Templates")
        let saved = VaultSettings.load(from: session.vault)
        #expect(saved.dailyTemplate == "Templates/Daily.md")
        #expect(saved.dailyFormat == "YYYY")
        #expect(session.dailyTemplatePath == "Templates/Daily.md")
        let text = try String(
            contentsOf: session.vault.rootURL.appendingPathComponent(".note62/settings.json"), encoding: .utf8)
        #expect(text.contains("ignore"))
        #expect(!text.contains("templatesFolder"))
        try session.setDailyTemplate("")
        #expect(VaultSettings.load(from: session.vault).dailyTemplate == nil)
    }

    @Test func aChangeKeepsWhatAnotherWindowSetAndHiddenFoldersAreNotOffered() async throws {
        let folder = try vaultFolder()
        try folder.write(".hidden/Inner/a.md", "a\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(session.templateFolderChoices == ["Forms", "Templates"])
        try folder.write(".note62/settings.json", #"{"dailyTemplate": "Templates/Daily.md"}"#)
        try session.setTemplatesFolder("Forms")
        #expect(VaultSettings.load(from: session.vault).dailyTemplate == "Templates/Daily.md")
        try folder.write(".note62/settings.json", #"{"templatesFolder": "Templates"}"#)
        try session.setDailyTemplate("Templates/Daily.md")
        #expect(VaultSettings.load(from: session.vault).templatesFolder == "Templates")
    }

    @Test func aChangeOfTheSettingsByAnotherWindowIsTakenOver() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.startFolderRolesWatch(interval: .milliseconds(20))
        try VaultSettings.saveTemplates(folder: "Forms", dailyTemplate: "Forms/Sheet.md", to: session.vault)
        #expect(await eventually { session.settings.templatesFolder == "Forms" })
        #expect(session.dailyTemplatePath == "Forms/Sheet.md")
        #expect(try await openTasks(session) == ["Templates/Daily.md", "Work.md"])
    }

    @Test func aSettingsFileThatIsNotReadableIsNotOverwritten() async throws {
        let folder = try vaultFolder()
        try folder.write(".note62/settings.json", "{ broken")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(throws: (any Error).self) { try session.setTemplatesFolder("Forms") }
    }
}
