import Foundation
import Testing

@testable import AgentKit

private let vaultFiles = [
    "Plan.md": "one\n",
    "Personal/Hidden.png": "x",
    "Photos/Locked.png.n62lock": "N62LOCK 1\n{}\nAAAA\n",
    "Photos/Open.png": "x",
]

/// 1x1 PNG, enough for the sniffing of the type.
private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0])

@Suite("ACP image in the prompt")
struct ACPImagePromptTests {
    @Test func theTypeOfAnImageComesFromItsBytes() {
        #expect(AgentImage.mimeType(of: png) == "image/png")
        #expect(AgentImage.mimeType(of: Data([0xFF, 0xD8, 0xFF, 0xE0])) == "image/jpeg")
        #expect(AgentImage.mimeType(of: Data("GIF89a....".utf8)) == "image/gif")
        #expect(AgentImage.mimeType(of: Data("RIFF\u{0}\u{0}\u{0}\u{0}WEBPVP8 ".utf8)) == "image/webp")
        #expect(AgentImage.mimeType(of: Data("<html>".utf8)) == nil)
        #expect(AgentImage.mimeType(of: Data()) == nil)
    }

    @Test func anImageGoesAsAnImageBlockWhenTheAgentTakesImages() async throws {
        let rig = try await ACPHarness.make(files: vaultFiles, promptImage: true)
        let context = AgentContext(images: [AgentImage(name: "shot.png", mimeType: "image/png", data: png)])
        let (blocks, skipped) = rig.client.promptBlocks(text: "What is this?", context: context, acceptsImages: true)
        #expect(blocks == [.text("What is this?"), .image(data: png, mimeType: "image/png")])
        #expect(skipped.isEmpty)
        #expect(
            blocks[1].json
                == .object(["type": "image", "data": .string(png.base64EncodedString()), "mimeType": "image/png"]))
        await rig.client.shutdown()
    }

    @Test func anImageIsNeverDroppedSilentlyForAnAgentWithoutImages() async throws {
        let rig = try await ACPHarness.make(files: vaultFiles)
        let context = AgentContext(images: [AgentImage(name: "shot.png", mimeType: "image/png", data: png)])
        let (blocks, skipped) = rig.client.promptBlocks(text: "x", context: context, acceptsImages: false)
        #expect(blocks == [.text("x")])
        #expect(skipped == ["shot.png"])
        // No path of any file is put into the text instead.
        #expect(!blocks.map { "\($0)" }.joined().contains("shot"))
        await rig.client.shutdown()
    }

    @Test func aLockedFileIsNeverSentAndAnUnknownTypeNeither() async throws {
        let rig = try await ACPHarness.make(files: vaultFiles, promptImage: true)
        let context = AgentContext(images: [
            AgentImage(name: "Locked.png.n62lock", mimeType: "image/png", data: png),
            AgentImage(name: "x.tiff", mimeType: "image/tiff", data: png),
        ])
        let (blocks, skipped) = rig.client.promptBlocks(text: "x", context: context, acceptsImages: true)
        #expect(blocks == [.text("x")])
        #expect(skipped == ["Locked.png.n62lock", "x.tiff"])
        await rig.client.shutdown()
    }

    @Test func theAgentReceivesTheImageOnTheWireAndRemoteAgentsToo() async throws {
        for remote in [false, true] {
            let rig = try await ACPHarness.make(
                files: vaultFiles, isRemote: remote, promptImage: true,
                other: { agent, method, id, _ in
                    if method == "session/prompt" { await agent.reply(id, ["stopReason": "end_turn"]) }
                })
            let session = try await rig.openSession()
            let agentInfo = try #require(await rig.client.agent)
            #expect(agentInfo.capabilities.promptImage)
            let context = AgentContext(images: [AgentImage(name: "shot.png", mimeType: "image/png", data: png)])
            let (blocks, _) = rig.client.promptBlocks(text: "Look", context: context, acceptsImages: true)
            _ = try await rig.client.prompt(session: session, blocks)
            let prompt = try #require(await rig.agent.requests("session/prompt").first?["params"]?["prompt"])
            let sent = try #require(prompt.arrayValue)
            #expect(sent.count == 2)
            #expect(sent[1]["type"]?.stringValue == "image")
            #expect(sent[1]["mimeType"]?.stringValue == "image/png")
            #expect(sent[1]["data"]?.stringValue == png.base64EncodedString())
            await rig.client.shutdown()
        }
    }

    @Test func anImageFileMustBeOneTheAgentMaySee() async throws {
        let env = try await Env(files: vaultFiles, excluded: ["Personal"])
        let access = env.configuration.access
        let root = access.vault.rootURL
        #expect(access.canSendImageFile(at: root.appendingPathComponent("Photos/Open.png")))
        #expect(!access.canSendImageFile(at: root.appendingPathComponent("Photos/Locked.png.n62lock")))
        // The plaintext next to a locked twin is not served.
        #expect(!access.canSendImageFile(at: root.appendingPathComponent("Photos/Locked.png")))
        #expect(!access.canSendImageFile(at: root.appendingPathComponent("Personal/Hidden.png")))
        #expect(access.canSendImageFile(at: URL(fileURLWithPath: "/tmp/elsewhere.png")))
    }

    @Test func anImageFromAFileIsAskedAboutAgainWhenItGoes() async throws {
        let rig = try await ACPHarness.make(files: vaultFiles, excluded: ["Personal"], promptImage: true)
        let root = rig.env.vault.rootURL
        let allowed = AgentImage(
            name: "Open.png", mimeType: "image/png", data: png, source: root.appendingPathComponent("Photos/Open.png"))
        let excluded = AgentImage(
            name: "Hidden.png", mimeType: "image/png", data: png,
            source: root.appendingPathComponent("Personal/Hidden.png"))
        let (blocks, skipped) = rig.client.promptBlocks(
            text: "x", context: AgentContext(images: [allowed, excluded]), acceptsImages: true)
        #expect(blocks == [.text("x"), .image(data: png, mimeType: "image/png")])
        #expect(skipped == ["Hidden.png"])
        await rig.client.shutdown()
    }
}
