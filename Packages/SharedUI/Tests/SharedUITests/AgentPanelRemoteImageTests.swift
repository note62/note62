import AgentKit
import Foundation
import Testing

@testable import SharedUI

/// A remote agent gets the pasted image over the relay as the same `image` block (the relay passes the messages of
/// the protocol on as they are). The server is a scripted socket in the process.
@MainActor
@Suite struct AgentPanelRemoteImageTests {
    private let picture = makeTestImage(width: 32, height: 24)

    private func imageBlocks(_ agent: ScriptedACPAgent) -> [JSONValue] {
        agent.messages.filter { $0["method"]?.stringValue == "session/prompt" }
            .flatMap { $0["params"]?["prompt"]?.arrayValue ?? [] }
            .filter { $0["type"]?.stringValue == "image" }
    }

    @Test func theImageReachesARemoteAgentThatTakesImages() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.panel.selectBackend(.remote(setup.agentID))
        let agent = ScriptedACPAgent([[.text("Seen.")]], acceptsImages: true)
        setup.connector.serve(agent)
        await setup.panel.attachImages([.data(picture, name: "Pasted image")])
        #expect(setup.panel.imageAttachments.count == 1)
        #expect(await setup.ask("What is this?"))
        let blocks = imageBlocks(agent)
        try #require(blocks.count == 1)
        #expect(blocks[0]["data"]?.stringValue == picture.base64EncodedString())
        #expect(blocks[0]["mimeType"]?.stringValue == "image/png")
        #expect(setup.panel.imageSupport == .accepted)
    }

    @Test func aRemoteAgentWithoutImagesGetsNoPromptAndTheFailureSaysWhy() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.panel.selectBackend(.remote(setup.agentID))
        let agent = ScriptedACPAgent([[.text("Seen.")]], acceptsImages: false)
        setup.connector.serve(agent)
        await setup.panel.attachImages([.data(picture, name: "Pasted image")])
        #expect(await setup.ask("What is this?"))
        #expect(!agent.messages.contains { $0["method"]?.stringValue == "session/prompt" })
        #expect(setup.failures.count == 1)
        #expect(setup.panel.imageSupport == .refused)
    }

    @Test func whatWasLearnedAboutOneServerDoesNotHoldForAnother() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.panel.selectBackend(.remote(setup.agentID))
        setup.connector.serve(ScriptedACPAgent([[.text("Seen.")]], acceptsImages: false))
        #expect(await setup.ask("Hello"))
        #expect(setup.panel.imageSupport == .refused)
        try await setup.settings.updateRemoteAgent(
            setup.agentID, name: "Server Agent", address: "http://127.0.0.1:9/other", agentID: "claude")
        #expect(setup.panel.imageSupport == .unknown)
        await setup.panel.attachImages([.data(picture, name: "Pasted image")])
        #expect(setup.panel.imageAttachments.count == 1)
    }
}
