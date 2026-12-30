import Foundation
import Testing

@testable import SharedUI
@testable import VaultKit

/// Holds each read of the settings watch back until the test lets it through.
private final class ReadGate: @unchecked Sendable {
    private let lock = NSLock()
    private var counts = (arrived: 0, permits: 0)

    var arrived: Int { lock.withLock { counts.arrived } }
    var permits: Int {
        get { lock.withLock { counts.permits } }
        set { lock.withLock { counts.permits = newValue } }
    }

    func pass() async {
        let turn = lock.withLock {
            counts.arrived += 1
            return counts.arrived
        }
        while permits < turn, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

private let volumeIgnoresCase = FileManager.default.fileExists(
    atPath: FileManager.default.temporaryDirectory.path.uppercased())

@MainActor
@Suite struct TemplateSettingsTests {
    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Templates/Daily.md", "- [ ] from the template\n")
        try folder.write("Forms/Sheet.md", "- [ ] from a form\n")
        try folder.write("Work.md", "- [ ] real\n")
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

    /// #1541: the default folder, which is not written in the settings.
    @Test func aRenameAMoveAndTheirUndoAreFollowedAtOnce() async throws {
        let folder = try vaultFolder()
        try folder.write("Areas/Home.md", "Text.\n")
        let session = try await makeIndexedSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        try session.setDailyTemplate("Templates/Daily.md")
        let rename = try #require(session.renameModel(for: "Templates"))
        rename.name = "Patterns"
        await rename.submit()
        #expect(session.templates.map(\.path) == ["Patterns/Daily.md"])
        #expect(session.dailyTemplatePath == "Patterns/Daily.md")
        #expect(session.folderIcon(atPath: "Patterns") == .template)
        #expect(try await openTasks(session) == ["Forms/Sheet.md", "Work.md"])

        _ = await session.moveItems(["Patterns"], into: "Areas")
        #expect(session.templates.map(\.path) == ["Areas/Patterns/Daily.md"])
        #expect(session.dailyTemplatePath == "Areas/Patterns/Daily.md")
        try await session.undoLastRefactor()
        #expect(session.templates.map(\.path) == ["Patterns/Daily.md"])
        #expect(session.dailyTemplatePath == "Patterns/Daily.md")
    }

    /// #1541: a move holds the lock when the choice comes; the choice keeps what the move wrote.
    @Test(arguments: [true, false])
    func aChoiceDuringAMoveKeepsWhatTheMoveWrote(choosesFolder: Bool) async throws {
        let folder = try vaultFolder()
        try folder.write(".note62/settings.json", #"{"dailyTemplate": "Templates/Daily.md"}"#)
        let session = try await makeIndexedSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        let vault = session.vault
        let moved = #"{"templatesFolder": "Patterns", "dailyTemplate": "Patterns/Daily.md"}"#
        let locked = DispatchSemaphore(value: 0)
        let move = Task.detached {
            try vault.serializingFolderRoles(requireLock: true) { _ in
                locked.signal()
                Thread.sleep(forTimeInterval: 0.3)
                try Data(moved.utf8).write(to: vault.rootURL.appendingPathComponent(".note62/settings.json"))
            }
        }
        waitFor(locked)
        if choosesFolder { try session.setTemplatesFolder("Forms") } else { try session.setDailyTemplate("") }
        try await move.value
        let saved = VaultSettings.load(from: vault)
        #expect(saved.templatesFolder == (choosesFolder ? "Forms" : "Patterns"))
        #expect(saved.dailyTemplate == (choosesFolder ? "Patterns/Daily.md" : nil))
    }

    /// Synchronous on purpose: the choice in Settings also waits on the main actor.
    private func waitFor(_ semaphore: DispatchSemaphore) { semaphore.wait() }

    @Test func aChangeOfTheSettingsByAnotherWindowIsTakenOver() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.startFolderRolesWatch(interval: .milliseconds(20))
        try VaultSettings.saveDailyTemplate("Forms/Sheet.md", to: session.vault)
        try VaultSettings.saveTemplatesFolder("Forms", to: session.vault)
        #expect(await eventually { session.settings.templatesFolder == "Forms" })
        #expect(session.dailyTemplatePath == "Forms/Sheet.md")
        #expect(try await openTasks(session) == ["Templates/Daily.md", "Work.md"])
    }

    @Test func aRestoreByAnotherWindowAfterALocalSaveIsTakenOver() async throws {
        let folder = try vaultFolder()
        try folder.write(".note62/settings.json", "{}")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.startFolderRolesWatch(interval: .milliseconds(200))
        // Both before the first read of the watch: the main actor is not given up in between.
        try session.setTemplatesFolder("Forms")
        try folder.write(".note62/settings.json", "{}")
        #expect(await eventually { session.settings.templatesFolder == "Templates" })
    }

    @Test func aReadFromBeforeALocalSaveIsNotAppliedAfterIt() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let gate = ReadGate()
        try folder.write(".note62/settings.json", #"{"templatesFolder": "Older"}"#)
        session.startFolderRolesWatch(interval: .milliseconds(10)) { vault in
            let read = VaultSettings.loadIfAvailable(from: vault)
            await gate.pass()
            return read
        }
        #expect(await eventually { gate.arrived == 1 })
        try session.setTemplatesFolder("Forms")
        gate.permits = 1
        // The next read has started, so the first one has been dealt with; it waits, so it changes nothing.
        #expect(await eventually { gate.arrived == 2 })
        #expect(session.settings.templatesFolder == "Forms")
    }

    /// The usual Mac volume ignores letter case, so `templates` in the settings is the folder `Templates`.
    @Test(.enabled(if: volumeIgnoresCase))
    func aSettingInAnotherLetterCaseNamesTheSameFolderEverywhere() async throws {
        let folder = try vaultFolder()
        try folder.write(".note62/settings.json", #"{"templatesFolder": "templates"}"#)
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(session.settings.templatesFolder == "Templates")
        #expect(session.templates.map(\.path) == ["Templates/Daily.md"])
        #expect(session.templateFolderChoices == ["Forms", "Templates"])
        #expect(!session.canSaveAsTemplate("Templates/Daily.md"))
        #expect(try await openTasks(session) == ["Forms/Sheet.md", "Work.md"])
        let isTemplate = try #require(session.index).tasksLeftOutFilter()
        #expect(isTemplate("Templates/Daily.md"))
        #expect(!isTemplate("Work.md"))
    }

    /// A vault with a damaged settings file does not open (#1321), so the file is damaged while the vault is open.
    @Test func aSettingsFileThatIsNotReadableIsNotOverwritten() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        try folder.write(".note62/settings.json", "{ broken")
        #expect(throws: (any Error).self) { try session.setTemplatesFolder("Forms") }
        let kept = try String(contentsOf: folder.url.appending(path: ".note62/settings.json"), encoding: .utf8)
        #expect(kept == "{ broken")
    }
}
