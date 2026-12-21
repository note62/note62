import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// Pasting an image into the composer: what the panel attaches and what an agent gets. The agents are scripted
/// (`ScriptedACPAgent`); no process starts and no model is asked anything.
@MainActor
@Suite struct AgentPanelImageTests {
    struct Setup {
        let folder: TempFolder
        let session: VaultSession
        let settings: AgentSettingsModel
        let agent: ScriptedACPAgent
        let panel: AgentPanelModel
    }

    private typealias Prompts = [[ScriptedACPAgent.Step]]

    private func setup(acceptsImages: Bool, prompts: Prompts = [[.text("Seen.")]]) async throws -> Setup {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n")
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        settings.addACPAgent(preset: ACPAgentCommand(id: "fake", name: "Fake Agent", executable: "fake-acp"))
        let agent = ScriptedACPAgent(prompts, acceptsImages: acceptsImages)
        await settings.refreshAllKeys()
        let panel = AgentPanelModel(
            session: session, settings: settings,
            acpLauncher: { command, directory in
                try await agent.launcher(command, directory)
            }, mcpServers: { _ in [] })
        return Setup(folder: folder, session: session, settings: settings, agent: agent, panel: panel)
    }

    private func finish(_ setup: Setup) {
        setup.panel.shutdown()
        setup.session.stop()
        withExtendedLifetime(setup.folder) {}
    }

    private func promptBlocks(_ agent: ScriptedACPAgent) -> [JSONValue] {
        agent.messages.filter { $0["method"]?.stringValue == "session/prompt" }.flatMap {
            $0["params"]?["prompt"]?.arrayValue ?? []
        }
    }

    private func imageBlocks(_ agent: ScriptedACPAgent) -> [JSONValue] {
        promptBlocks(agent).filter { $0["type"]?.stringValue == "image" }
    }

    private func failureTexts(_ panel: AgentPanelModel) -> [String] {
        panel.entries.compactMap {
            if case .failure(.other(let text)) = $0.kind { text } else { nil }
        }
    }

    private let picture = makeTestImage(width: 32, height: 24)

    @Test func aPastedImageIsAttachedAndCanBeTakenOff() async throws {
        let setup = try await setup(acceptsImages: true)
        defer { finish(setup) }
        await setup.panel.attachImages([.data(picture, name: "Pasted image")])
        #expect(setup.panel.imageAttachments.count == 1)
        #expect(setup.panel.imageNotice == nil)
        #expect(setup.panel.attachedContext.images == setup.panel.imageAttachments)
        setup.panel.removeImage(setup.panel.imageAttachments[0].id)
        #expect(setup.panel.imageAttachments.isEmpty)
    }

    @Test func theImageGoesToAnAgentThatTakesImagesAsAnImageBlock() async throws {
        let setup = try await setup(acceptsImages: true)
        defer { finish(setup) }
        await setup.panel.attachImages([.data(picture, name: "Pasted image")])
        setup.panel.draft = "What is this?"
        setup.panel.send()
        #expect(await eventually { !setup.panel.isRunning })
        let blocks = imageBlocks(setup.agent)
        try #require(blocks.count == 1)
        #expect(blocks[0]["mimeType"]?.stringValue == "image/png")
        #expect(blocks[0]["data"]?.stringValue == picture.base64EncodedString())
        // No path of a file and no name of the image went as text.
        let texts = promptBlocks(setup.agent).compactMap { $0["text"]?.stringValue }
        #expect(texts == ["What is this?"])
        #expect(!promptBlocks(setup.agent).contains { $0["type"]?.stringValue == "resource_link" })
        // The attachment is used up by the message.
        #expect(setup.panel.imageAttachments.isEmpty)
        #expect(failureTexts(setup.panel).isEmpty)
    }

    @Test func anAgentThatTakesNoImagesFailsTheMessageWithAClearTextAndSendsNoPrompt() async throws {
        let setup = try await setup(acceptsImages: false)
        defer { finish(setup) }
        // Not known before the agent is started: the image is accepted, the message is what finds out.
        #expect(setup.panel.imageSupport == .unknown)
        await setup.panel.attachImages([.data(picture, name: "Pasted image")])
        #expect(setup.panel.imageAttachments.count == 1)
        setup.panel.draft = "What is this?"
        setup.panel.send()
        #expect(await eventually { !setup.panel.isRunning })
        #expect(failureTexts(setup.panel).count == 1)
        #expect(failureTexts(setup.panel).first?.contains("does not accept images") == true)
        #expect(!setup.agent.messages.contains { $0["method"]?.stringValue == "session/prompt" })
        // From now on it is known, so a paste is refused with the same words, and nothing is attached.
        #expect(setup.panel.imageSupport == .refused)
        await setup.panel.attachImages([.data(picture, name: "Pasted image")])
        #expect(setup.panel.imageAttachments.isEmpty)
        #expect(setup.panel.imageNotice == AgentImageRejection.unsupportedByAgent.message)
    }

    @Test func aMessageWithAnImageIsHeldBackWhenTheAgentIsKnownNotToTakeImages() async throws {
        let setup = try await setup(acceptsImages: true, prompts: [[.text("one")], [.text("two")]])
        defer { finish(setup) }
        setup.panel.draft = "Hello"
        setup.panel.send()
        #expect(await eventually { !setup.panel.isRunning })
        #expect(setup.panel.imageSupport == .accepted)
        await setup.panel.attachImages([.data(picture, name: "Pasted image")])
        // The person switches to the direct API, which takes no images: the message stays as it is.
        #expect(await setup.settings.saveKey("sk-test"))
        setup.panel.selectBackend(.api)
        setup.panel.draft = "Look at this"
        let entries = setup.panel.entries.count
        setup.panel.send()
        #expect(setup.panel.imageNotice == AgentImageRejection.unsupportedByAgent.message)
        #expect(setup.panel.draft == "Look at this")
        #expect(setup.panel.imageAttachments.count == 1)
        #expect(setup.panel.entries.count == entries)
    }

    @Test func theDirectApiAndTheDeviceModelTakeNoImages() async throws {
        let setup = try await setup(acceptsImages: true)
        defer { finish(setup) }
        setup.panel.selectBackend(.api)
        #expect(setup.panel.imageSupport == .refused)
        await setup.panel.attachImages([.data(picture, name: "Pasted image")])
        #expect(setup.panel.imageAttachments.isEmpty)
        #expect(setup.panel.imageNotice != nil)
    }

    @Test func aLockedFileAndATextFileAreNotAttached() async throws {
        let setup = try await setup(acceptsImages: true)
        defer { finish(setup) }
        try setup.folder.writeBytes("Photos/cat.png.n62lock", [UInt8](picture))
        try setup.folder.write("Photos/notes.txt", "text\n")
        await setup.panel.attachImages([.file(setup.folder.url.appendingPathComponent("Photos/cat.png.n62lock"))])
        #expect(setup.panel.imageAttachments.isEmpty)
        #expect(setup.panel.imageNotice == AgentImageRejection.locked.message)
        await setup.panel.attachImages([.file(setup.folder.url.appendingPathComponent("Photos/notes.txt"))])
        #expect(setup.panel.imageAttachments.isEmpty)
        #expect(setup.panel.imageNotice == AgentImageRejection.notAnImage.message)
    }

    @Test func aCopiedImageFileIsAttachedAsAnImageNotAsAPath() async throws {
        let setup = try await setup(acceptsImages: true)
        defer { finish(setup) }
        try setup.folder.writeBytes("Photos/cat.png", [UInt8](picture))
        await setup.panel.attachImages([.file(setup.folder.url.appendingPathComponent("Photos/cat.png"))])
        #expect(setup.panel.imageAttachments.map(\.name) == ["cat.png"])
        #expect(setup.panel.draft.isEmpty)
        setup.panel.draft = "Describe"
        setup.panel.send()
        #expect(await eventually { !setup.panel.isRunning })
        #expect(imageBlocks(setup.agent).count == 1)
        #expect(!promptBlocks(setup.agent).compactMap { $0["text"]?.stringValue }.contains { $0.contains("cat.png") })
    }

    @Test func thereIsALimitOfImagesInOneMessage() async throws {
        let setup = try await setup(acceptsImages: true)
        defer { finish(setup) }
        await setup.panel.attachImages(Array(repeating: .data(picture, name: "Pasted image"), count: 6))
        #expect(setup.panel.imageAttachments.count == AgentImage.maxCount)
        #expect(setup.panel.imageNotice == AgentImageRejection.tooMany.message)
    }

    @Test func anImageThatFailedIsSentAgainByTryAgain() async throws {
        let setup = try await setup(
            acceptsImages: true, prompts: [[.fail(code: -32603, message: "boom")], [.text("ok")]])
        defer { finish(setup) }
        await setup.panel.attachImages([.data(picture, name: "Pasted image")])
        setup.panel.draft = "Look"
        setup.panel.send()
        #expect(await eventually { !setup.panel.isRunning })
        let failed = try #require(setup.panel.entries.first { if case .failure = $0.kind { true } else { false } })
        #expect(setup.panel.canRetry(failure: failed.id))
        setup.panel.retryLastMessage()
        #expect(await eventually { !setup.panel.isRunning })
        #expect(imageBlocks(setup.agent).count == 2)
    }

    @Test func aMessageWaitsForAnImageThatIsStillBeingMade() async throws {
        let setup = try await setup(acceptsImages: true)
        defer { finish(setup) }
        setup.panel.draft = "Look"
        #expect(setup.panel.canSend)
        let big = makeTestImage(width: 1_600, height: 1_200, noise: true)
        let intake = Task { await setup.panel.attachImages([.data(big, name: "Pasted image")]) }
        await Task.yield()
        #expect(setup.panel.pendingImageIntake == 1)
        #expect(!setup.panel.canSend)
        setup.panel.send()
        #expect(setup.panel.entries.isEmpty)
        await intake.value
        #expect(setup.panel.canSend)
        setup.panel.send()
        #expect(await eventually { !setup.panel.isRunning })
        #expect(imageBlocks(setup.agent).count == 1)
    }

    @Test func aFileFromTheVaultIsAskedAboutAgainWhenTheMessageGoes() async throws {
        let setup = try await setup(acceptsImages: true, prompts: [[.text("one")], [.text("two")]])
        defer { finish(setup) }
        try setup.folder.writeBytes("Photos/cat.png", [UInt8](picture))
        await setup.panel.attachImages([.file(setup.folder.url.appendingPathComponent("Photos/cat.png"))])
        #expect(setup.panel.imageAttachments.first?.source != nil)
        // The folder is excluded after the image was pasted.
        setup.settings.updateSettings(for: setup.session.vault.id) { $0.excludedFolders.append("Photos") }
        setup.panel.draft = "Look"
        setup.panel.send()
        #expect(await eventually { !setup.panel.isRunning })
        #expect(imageBlocks(setup.agent).isEmpty)
        let skipped = setup.panel.entries.contains { if case .skipped = $0.kind { true } else { false } }
        #expect(skipped)
    }
}

@MainActor
@Suite struct AgentPanelImageCacheTests {
    @Test func anotherArgumentOrVariableOfALocalAgentMakesTheLearnedCapabilityUnknown() async throws {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n")
        let session = try await makeIndexedSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        settings.addACPAgent(
            preset: ACPAgentCommand(id: "node", name: "Node Agent", executable: "node", arguments: ["old.js"]))
        let agent = ScriptedACPAgent([[.text("Seen.")]], acceptsImages: true)
        await settings.refreshAllKeys()
        let panel = AgentPanelModel(
            session: session, settings: settings,
            acpLauncher: { command, directory in
                try await agent.launcher(command, directory)
            }, mcpServers: { _ in [] })
        defer { panel.shutdown() }
        panel.draft = "Hello"
        panel.send()
        #expect(await eventually { !panel.isRunning })
        #expect(panel.imageSupport == .accepted)
        let id = try #require(settings.settings.acpAgents.first?.id)
        settings.updateSettings(for: nil) { $0.acpAgents[0].arguments = ["image.js"] }
        #expect(panel.acpAgent(id)?.arguments == ["image.js"])
        #expect(panel.imageSupport == .unknown)
        settings.updateSettings(for: nil) { $0.acpAgents[0].arguments = ["old.js"] }
        #expect(panel.imageSupport == .accepted)
        settings.updateSettings(for: nil) { $0.acpAgents[0].environment = ["MODE": "images"] }
        #expect(panel.imageSupport == .unknown)
    }
}
