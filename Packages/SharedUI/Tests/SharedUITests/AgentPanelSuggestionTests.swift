import AgentKit
import Foundation
import IntelligenceKit
import Testing
import VaultKit

@testable import SharedUI

/// A model of the device that answers with a fixed text and keeps what it was told.
private final class RecordingOnDeviceModel: OnDeviceModel, @unchecked Sendable {
    let availability: OnDeviceAvailability = .available
    let answer: String
    private let lock = NSLock()
    private var recorded: [String] = []

    init(_ answer: String) { self.answer = answer }

    var instructions: [String] { lock.withLock { recorded } }

    func respond(instructions: String, prompt: String) -> AsyncThrowingStream<String, any Error> {
        lock.withLock { recorded.append(instructions) }
        let answer = answer
        return AsyncThrowingStream { continuation in
            continuation.yield(answer)
            continuation.finish()
        }
    }
}

/// The suggestions of tags and of a title in the panel: what goes to the model, what is proposed, and that nothing
/// is changed before the person agrees.
@MainActor
@Suite struct AgentPanelSuggestionTests {
    struct Setup {
        let folder: TempFolder
        let session: VaultSession
        let settings: AgentSettingsModel
        let panel: AgentPanelModel
    }

    private func setup(onDevice: RecordingOnDeviceModel, selection: String? = nil) async throws -> Setup {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n\nWater the plants.\n")
        try folder.write("Open.md", "Text #gardening #shared\n")
        try folder.write("Secret/Plan.md", "Text #secret-plan #shared\n")
        try folder.write("Stale.md", "Text #stale-tag #shared\n")
        try folder.write("Garden Notes.md", "Other note in the same folder\n")
        try folder.write("Locked Away.md.n62lock", "N62LOCK")
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore([:]))
        settings.addExcludedFolder("Secret")
        let context = AgentComposerContext(
            note: "Garden.md", selection: selection.map { AgentContext.Selection(path: "Garden.md", text: $0) })
        let panel = AgentPanelModel(
            vault: session.vault, settings: settings, indexProvider: { session.index }, context: { context },
            providerFactory: { _, _ in ScriptedAgentProvider([]) }, onDevice: onDevice)
        return Setup(folder: folder, session: session, settings: settings, panel: panel)
    }

    private func finish(_ setup: Setup) {
        setup.panel.shutdown()
        setup.session.stop()
        withExtendedLifetime(setup.folder) {}
    }

    private func proposal(in panel: AgentPanelModel) -> EditProposal? {
        for entry in panel.entries {
            if case .proposal(let proposal, _, _) = entry.kind { return proposal }
        }
        return nil
    }

    @Test func suggestedTagsPreferTheTagsOfTheVaultButNotThoseOfExcludedFolders() async throws {
        let model = RecordingOnDeviceModel("gardening\nwatering")
        let setup = try await setup(onDevice: model)
        defer { finish(setup) }

        setup.panel.runQuickAction(.suggestTags, on: .note)
        #expect(await eventually { !setup.panel.isRunning && proposal(in: setup.panel) != nil })

        let found = try #require(proposal(in: setup.panel))
        #expect(found.proposedText == "---\ntags: [gardening, watering]\n---\n# Garden\n\nWater the plants.\n")
        #expect(found.summary == QuickActionText.title(.suggestTags, .note))
        let told = try #require(model.instructions.first)
        #expect(told.contains("gardening"))
        #expect(told.contains("shared"))
        // The tag of a note in a folder excluded from the agent is not shown to the model.
        #expect(!told.contains("secret-plan"))
        // Nothing is written before the approval.
        let before = try setup.folder.text("Garden.md")
        #expect(before == "# Garden\n\nWater the plants.\n")

        await setup.panel.approve(found.id)
        let after = try setup.folder.text("Garden.md")
        #expect(after == "---\ntags: [gardening, watering]\n---\n# Garden\n\nWater the plants.\n")
    }

    @Test func aNoteLockedAfterIndexingGivesNoTagsToTheModel() async throws {
        let model = RecordingOnDeviceModel("gardening")
        let setup = try await setup(onDevice: model)
        defer { finish(setup) }
        // The index still has the plain record of Stale.md, but on the disk it has a locked twin now.
        try setup.folder.write("Stale.md.n62lock", "N62LOCK")

        setup.panel.runQuickAction(.suggestTags, on: .note)
        #expect(await eventually { !setup.panel.isRunning && proposal(in: setup.panel) != nil })

        let told = try #require(model.instructions.first)
        #expect(told.contains("gardening"))
        #expect(!told.contains("stale-tag"))
    }

    @Test func aSuggestedTitleGoesToTheRenameDialogAndRenamesNothing() async throws {
        let setup = try await setup(onDevice: RecordingOnDeviceModel("Garden Notes"))
        defer { finish(setup) }
        var suggested: [(String, String)] = []

        setup.panel.runQuickAction(.suggestTitle, on: .note) { path, name in
            suggested.append((path, name))
            return true
        }
        #expect(await eventually { !setup.panel.isRunning && !suggested.isEmpty })

        // "Garden Notes" is taken by a note of the folder, and "Locked Away" by a locked one.
        #expect(suggested.count == 1)
        #expect(suggested.first?.0 == "Garden.md")
        #expect(suggested.first?.1 == "Garden Notes 2")
        #expect(proposal(in: setup.panel) == nil)
        let texts = setup.panel.entries.compactMap { entry -> String? in
            if case .assistant(let text) = entry.kind { text } else { nil }
        }
        #expect(texts == [QuickActionText.titleSuggested("Garden Notes 2")])
        let note = try setup.folder.text("Garden.md")
        #expect(note == "# Garden\n\nWater the plants.\n")
        #expect(FileManager.default.fileExists(atPath: setup.folder.url.appendingPathComponent("Garden.md").path))
    }

    @Test func aLockedNameIsTakenToo() async throws {
        let setup = try await setup(onDevice: RecordingOnDeviceModel("Locked Away"))
        defer { finish(setup) }
        var names: [String] = []

        setup.panel.runQuickAction(.suggestTitle, on: .note) { _, name in
            names.append(name)
            return true
        }
        #expect(await eventually { !setup.panel.isRunning && !names.isEmpty })

        #expect(names == ["Locked Away 2"])
    }

    @Test func theReplyDoesNotPromiseADialogThatDidNotOpen() async throws {
        let setup = try await setup(onDevice: RecordingOnDeviceModel("Fresh Name"))
        defer { finish(setup) }

        setup.panel.runQuickAction(.suggestTitle, on: .note) { _, _ in false }
        #expect(await eventually { !setup.panel.isRunning && !setup.panel.entries.isEmpty })

        let texts = setup.panel.entries.compactMap { entry -> String? in
            if case .assistant(let text) = entry.kind { text } else { nil }
        }
        #expect(texts == [QuickActionText.titleNotRenamable("Fresh Name")])
    }

    @Test func tagsAndTitleAreNeverRunOnASelection() async throws {
        let model = RecordingOnDeviceModel("x")
        let setup = try await setup(onDevice: model, selection: "Water")
        defer { finish(setup) }

        setup.panel.runQuickAction(.suggestTags, on: .selection)
        setup.panel.runQuickAction(.suggestTitle, on: .selection)

        #expect(setup.panel.entries.isEmpty)
        #expect(model.instructions.isEmpty)
        #expect(!QuickAction.suggestTags.worksOnSelection)
        #expect(!QuickAction.suggestTitle.worksOnSelection)
    }

    @Test func theNewFailuresHaveTexts() {
        let errors: [QuickActionError] = [.unsupportedScope, .noNewTags, .frontmatterNotEditable, .titleTaken]
        for error in errors { #expect(!QuickActionText.failure(error).isEmpty) }
        #expect(QuickActionText.titleSuggested("Name").contains("Name"))
    }
}
