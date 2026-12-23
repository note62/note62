import AgentKit
import Foundation
import IntelligenceKit
import Testing
import VaultKit

@testable import SharedUI

/// What a phone or a tablet attaches (library, camera, files) and which quick actions it offers. Synthetic data, a
/// scripted agent and no network.
@MainActor
@Suite struct AgentPanelIntakeTests {
    struct Setup {
        let folder: TempFolder
        let session: VaultSession
        let settings: AgentSettingsModel
        let panel: AgentPanelModel
    }

    private func setup(
        key: ProviderChoice? = .anthropic, note: String? = "Garden.md", selection: String? = "Buy seeds",
        excluded: [String] = []
    ) async throws -> Setup {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n\n- [ ] Buy seeds\n")
        try folder.write("Private/Diary.md", "diary\n")
        try folder.write("Data/table.csv", "a,b\n1,2\n")
        try folder.write("Data/secret.txt.n62lock", "N62LOCK 1\n{}\nAAAA\n")
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore([:]))
        if let key { #expect(await settings.saveKey("sk-test", for: key.kind)) }
        settings.addACPAgent(preset: ACPAgentCommand(id: "fake", name: "Fake Agent", executable: "fake-acp"))
        if !excluded.isEmpty { settings.updateSettings(for: session.vault.id) { $0.excludedFolders = excluded } }
        let context = AgentComposerContext(
            note: note,
            selection: note.flatMap { path in selection.map { AgentContext.Selection(path: path, text: $0) } })
        let panel = AgentPanelModel(
            vault: session.vault, settings: settings, indexProvider: { session.index }, context: { context },
            providerFactory: { _, _ in ScriptedAgentProvider([]) })
        panel.conform(to: .iOS)
        panel.refreshContext()
        return Setup(folder: folder, session: session, settings: settings, panel: panel)
    }

    private func finish(_ setup: Setup) {
        setup.panel.shutdown()
        setup.session.stop()
        withExtendedLifetime(setup.folder) {}
    }

    @Test func thePicturesAreOfferedOnlyWhereTheAgentTakesThem() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        // The direct API takes text and PDF files, not pictures.
        setup.panel.selectProvider(.anthropic)
        #expect(setup.panel.attachmentSources(.iOS, hasCamera: true, hasPastedImage: true) == [.file])
        // A local agent is not offered on iOS at all.
        setup.panel.selectBackend(.acp("fake"))
        #expect(setup.panel.attachmentSources(.iOS, hasCamera: true, hasPastedImage: true).isEmpty)
        // Before an ACP agent starts, what it takes is unknown, so the pictures are offered.
        #expect(
            setup.panel.attachmentSources(.unrestricted, hasCamera: true, hasPastedImage: true)
                == [.library, .camera, .file, .paste])
        #expect(
            setup.panel.attachmentSources(.unrestricted, hasCamera: false, hasPastedImage: false)
                == [.library, .file])
    }

    @Test func nothingIsOfferedWithoutAnAgentThatIsSetUp() async throws {
        let setup = try await setup(key: nil)
        defer { finish(setup) }
        #expect(setup.panel.attachmentSources(.iOS, hasCamera: true, hasPastedImage: true).isEmpty)
    }

    @Test func aChosenFileIsAttachedAndAProtectedOrTooLargeOneIsRefused() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        let data = setup.folder.url.appendingPathComponent("Data")
        await setup.panel.attachChosenFiles(.success([data.appendingPathComponent("table.csv")]))
        #expect(setup.panel.fileAttachments.map(\.name) == ["table.csv"])
        #expect(setup.panel.pendingImageIntake == 0)
        await setup.panel.attachChosenFiles(.success([data.appendingPathComponent("secret.txt.n62lock")]))
        #expect(setup.panel.imageNotice == AgentFileRejection.problem(.locked(name: "secret.txt.n62lock")).message)
        try setup.folder.write("Data/big.txt", String(repeating: "a", count: AgentFile.maxBytes + 1))
        await setup.panel.attachChosenFiles(.success([data.appendingPathComponent("big.txt")]))
        #expect(setup.panel.imageNotice == AgentFileRejection.problem(.tooLarge(name: "big.txt")).message)
        #expect(setup.panel.fileAttachments.count == 1)
    }

    @Test func aCancelledChoiceChangesNothing() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        await setup.panel.attachChosenFiles(.success([setup.folder.url.appendingPathComponent("Data")]))
        let notice = setup.panel.imageNotice
        #expect(notice != nil)
        await setup.panel.attachChosenFiles(.failure(CocoaError(.userCancelled)))
        await setup.panel.attachChosenFiles(.success([]))
        await setup.panel.attachPhotos([], name: "Photo")
        #expect(setup.panel.imageNotice == notice)
        #expect(setup.panel.fileAttachments.isEmpty && setup.panel.imageAttachments.isEmpty)
    }

    @Test func picturesAreAttachedFromMemoryAndWhatCannotBeReadIsReported() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        setup.panel.selectBackend(.acp("fake"))
        let picture = makeTestImage(width: 16, height: 16)
        await setup.panel.attachPhotos([{ picture }], name: "Photo")
        #expect(setup.panel.imageAttachments.map(\.name) == ["Photo"])
        // No file of its own: there is no copy to delete.
        #expect(setup.panel.imageAttachments.allSatisfy { $0.source == nil })
        await setup.panel.attachPhotos([{ nil }], name: "Photo")
        #expect(setup.panel.imageNotice == AgentImageRejection.unreadable.message)
        await setup.panel.attachPhotos([{ Data("not a picture".utf8) }], name: "Photo")
        #expect(setup.panel.imageNotice == AgentImageRejection.notAnImage.message)
        #expect(setup.panel.imageAttachments.count == 1)
        #expect(setup.panel.pendingImageIntake == 0)
    }

    @Test func quickActionsOfTheSelectionAndTheNoteAreOffered() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        let offered = setup.panel.offeredQuickActions(.iOS)
        #expect(offered.count == 12)
        #expect(!offered.contains { $0.target == .selection && !$0.action.worksOnSelection })
        let withoutSelection = try await self.setup(selection: nil)
        defer { finish(withoutSelection) }
        #expect(withoutSelection.panel.offeredQuickActions(.iOS).allSatisfy { $0.target == .note })
        #expect(withoutSelection.panel.offeredQuickActions(.iOS).count == 7)
    }

    @Test(arguments: ["Private/Diary.md", "Data/secret.txt.n62lock", nil])
    func noQuickActionForALockedExcludedOrMissingNote(note: String?) async throws {
        let setup = try await setup(note: note, excluded: ["Private"])
        defer { finish(setup) }
        #expect(setup.panel.offeredQuickActions(.iOS).isEmpty)
    }

    @Test func noQuickActionWithoutAKeyOfAProvider() async throws {
        let setup = try await setup(key: nil)
        defer { finish(setup) }
        #expect(setup.panel.offeredQuickActions(.iOS).isEmpty)
    }
}
