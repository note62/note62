import Foundation
import Testing
import VaultKit

@testable import AgentKit

private let vaultFiles = [
    "Plan.md": "one\n",
    "Docs/Report.pdf": "%PDF-1.7 report",
    "Docs/Notes.txt": "plain notes\n",
    "Personal/Hidden.txt": "hidden\n",
    "Docs/Locked.txt.n62lock": "N62LOCK 1\n{}\nAAAA\n",
]

private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0])
private let pdf = Data("%PDF-1.7 content".utf8)

private func textFile(_ name: String = "notes.txt", _ text: String = "hello", source: URL? = nil) -> AgentFile {
    AgentFile(name: name, data: Data(text.utf8), source: source)
}

@Suite("Attached files: the types and the limits")
struct AgentFileTypeTests {
    @Test func theTypeComesFromTheContentFirst() {
        #expect(AgentFile.classify(name: "x.bin", data: pdf).kind == .pdf)
        #expect(AgentFile.classify(name: "scan", data: png) == (.image, "image/png"))
        #expect(AgentFile.classify(name: "a.md", data: Data("# a".utf8)) == (.text, "text/markdown"))
        #expect(AgentFile.classify(name: "main.swift", data: Data("let a = 1".utf8)) == (.text, "text/plain"))
        let binary = Data([0, 1, 2, 3, 0, 255])
        #expect(AgentFile.classify(name: "book.xlsx", data: binary).kind == .other)
        #expect(AgentFile.classify(name: "unknown", data: binary).mimeType == "application/octet-stream")
        // A name that says "image" does not make an image of text.
        #expect(AgentFile.classify(name: "fake.png", data: Data("not an image".utf8)).kind == .text)
    }

    @Test func aMultibyteCharacterAtTheEdgeOfAPrefixDoesNotMakeTextBinary() {
        // 65,535 ASCII characters and one two-byte character: valid UTF-8 whose first 65,536 bytes are not.
        let text = String(repeating: "a", count: 65_535) + "é"
        #expect(AgentFile.classify(name: "long", data: Data(text.utf8)).kind == .text)
    }

    @Test func filesThatAreImagesCountAgainstTheImageLimit() {
        let image = AgentImage(name: "i.png", mimeType: "image/png", data: png)
        let pngFiles = (0..<4).map { AgentFile(name: "f\($0).png", data: png) }
        let context = AgentContext(images: [image, image, image, image], files: pngFiles)
        #expect(pngFiles.allSatisfy { $0.kind == .image })
        #expect(AgentAttachmentProblem.check(images: context.images, files: context.files) == nil)
        #expect(context.attachmentProblem == .tooMany)
    }

    @Test func theLimitsAreChecked() {
        let big = AgentFile(name: "big.pdf", mimeType: "application/pdf", data: Data(count: AgentFile.maxBytes + 1))
        #expect(AgentAttachmentProblem.check(images: [], files: [big]) == .tooLarge(name: "big.pdf"))
        let bigText = textFile("big.txt", String(repeating: "a", count: AgentFile.maxTextBytes + 1))
        #expect(AgentAttachmentProblem.check(images: [], files: [bigText]) == .tooLarge(name: "big.txt"))
        let many = (0...AgentFile.maxCount).map { textFile("f\($0).txt") }
        #expect(AgentAttachmentProblem.check(images: [], files: many) == .tooMany)
        let half = AgentFile.maxTotalBytes / 2 + 1
        let pair = (0..<2).map {
            AgentFile(name: "p\($0).pdf", mimeType: "application/pdf", data: Data(count: min(half, AgentFile.maxBytes)))
        }
        let image = AgentImage(name: "i.png", mimeType: "image/png", data: Data(count: AgentImage.maxBytes))
        #expect(AgentAttachmentProblem.check(images: [image, image, image, image], files: pair) == .totalTooLarge)
        #expect(AgentAttachmentProblem.check(images: [], files: [textFile()]) == nil)
    }

    @Test func theHistoryKeepsTheNameTheTypeAndTheSizeOnly() throws {
        let context = AgentContext(
            images: [AgentImage(name: "shot.png", mimeType: "image/png", data: png)],
            files: [AgentFile(name: "r.pdf", data: pdf)])
        let info = context.attachmentInfo
        #expect(
            info == [
                AgentAttachmentInfo(name: "shot.png", kind: .image, mimeType: "image/png", byteCount: png.count),
                AgentAttachmentInfo(name: "r.pdf", kind: .pdf, mimeType: "application/pdf", byteCount: pdf.count),
            ])
        let json = try String(bytes: JSONEncoder().encode(info), encoding: .utf8) ?? ""
        #expect(!json.contains(png.base64EncodedString()) && !json.contains("content"))
    }
}

@Suite("Attached files: the direct API")
struct AgentFileSessionTests {
    @Test func aTextFileGoesAsTextWithItsNameToAnyProvider() async throws {
        let env = try await Env(files: vaultFiles)
        let provider = ScriptedProvider([ScriptedProvider.reply("ok")])
        let session = env.session(provider: provider)
        let context = AgentContext(files: [textFile("todo <1>.txt", "buy milk")])
        _ = try await collect(await session.send("Read it", context: context))
        let content = try #require(provider.requests.first?.messages.first?.content)
        #expect(content.count == 1)
        guard case .text(let text) = content[0] else {
            Issue.record("expected text")
            return
        }
        #expect(text.contains("<file name=\"todo &lt;1>.txt\">\nbuy milk"))
        #expect(text.contains("</file>"))
        #expect(text.hasSuffix("Read it"))
    }

    @Test func imagesAndPDFGoAsBlocksToAProviderThatTakesThemAndNothingIsSentOtherwise() async throws {
        let env = try await Env(files: vaultFiles)
        let taking = ScriptedProvider([ScriptedProvider.reply("ok")], acceptsBinaryAttachments: true)
        let session = env.session(provider: taking)
        let context = AgentContext(
            images: [AgentImage(name: "shot.png", mimeType: "image/png", data: png)],
            files: [AgentFile(name: "r.pdf", data: pdf), textFile()])
        _ = try await collect(await session.send("Look", context: context))
        let content = try #require(taking.requests.first?.messages.first?.content)
        #expect(content.count == 3)
        #expect(content[0] == .image(mimeType: "image/png", data: png))
        #expect(content[1] == .document(name: "r.pdf", mimeType: "application/pdf", data: pdf))

        let refusing = ScriptedProvider([ScriptedProvider.reply("ok")])
        let other = env.session(provider: refusing)
        await #expect(throws: AgentError.attachment(.imagesUnsupported)) {
            _ = try await collect(await other.send("Look", context: AgentContext(images: context.images)))
        }
        await #expect(throws: AgentError.attachment(.pdfUnsupported(name: "r.pdf"))) {
            _ = try await collect(await other.send("Look", context: AgentContext(files: [context.files[0]])))
        }
        #expect(refusing.requests.isEmpty)
        // A refused message leaves the conversation as it was.
        #expect(await other.history.isEmpty)
    }

    @Test func aFileTypeTheModelCannotTakeIsRefusedWithAReason() async throws {
        let env = try await Env(files: vaultFiles)
        let session = env.session(provider: ScriptedProvider([ScriptedProvider.reply("ok")]))
        let sheet = AgentFile(name: "book.xlsx", data: Data([0, 1, 2, 0, 255]))
        await #expect(throws: AgentError.attachment(.typeUnsupported(name: "book.xlsx"))) {
            _ = try await collect(await session.send("x", context: AgentContext(files: [sheet])))
        }
        #expect(AgentError.attachment(.typeUnsupported(name: "book.xlsx")).description.contains("book.xlsx"))
    }

    @Test func aProtectedOrHiddenFileIsNeverSent() async throws {
        let env = try await Env(files: vaultFiles, excluded: ["Personal"])
        let provider = ScriptedProvider([ScriptedProvider.reply("ok")])
        let session = env.session(provider: provider)
        let hidden = textFile("Hidden.txt", source: env.root.appendingPathComponent("Personal/Hidden.txt"))
        await #expect(throws: AgentError.attachment(.locked(name: "Hidden.txt"))) {
            _ = try await collect(await session.send("x", context: AgentContext(files: [hidden])))
        }
        let locked = textFile("Locked.txt.n62lock")
        await #expect(throws: AgentError.attachment(.locked(name: "Locked.txt.n62lock"))) {
            _ = try await collect(await session.send("x", context: AgentContext(files: [locked])))
        }
        #expect(provider.requests.isEmpty)
    }

    @Test func aFileFromTheVaultCountsAsContentThatEnteredTheConversation() async throws {
        let env = try await Env(files: vaultFiles)
        let session = env.session(provider: ScriptedProvider([ScriptedProvider.reply("ok")]))
        let notes = textFile("Notes.txt", "plain notes", source: env.root.appendingPathComponent("Docs/Notes.txt"))
        let events = try await collect(await session.send("x", context: AgentContext(files: [notes])))
        #expect(events.contains(.contentEntered(paths: ["Docs/Notes.txt"])))
    }

    @Test func aFileOverwrittenWithALockedPayloadAfterItWasAttachedIsNotSent() async throws {
        let env = try await Env(files: vaultFiles)
        try "\u{FEFF}N62LOCK 1\n{}\nAAAA\n".write(
            to: env.root.appendingPathComponent("Docs/Notes.txt"), atomically: true, encoding: .utf8)
        let notes = textFile("Notes.txt", "plain notes", source: env.root.appendingPathComponent("Docs/Notes.txt"))
        let provider = ScriptedProvider([ScriptedProvider.reply("ok")])
        await #expect(throws: AgentError.attachment(.locked(name: "Notes.txt"))) {
            _ = try await collect(
                await env.session(provider: provider).send("x", context: AgentContext(files: [notes])))
        }
        #expect(provider.requests.isEmpty)
        #expect(!env.configuration.access.canSendImageFile(at: env.root.appendingPathComponent("Docs/Notes.txt")))
    }

    @Test func anImageThatIsAFileCountsAgainstTheSizeOfAnImage() {
        let big = AgentFile(name: "big.png", data: png + Data(count: AgentImage.maxBytes))
        #expect(big.kind == .image)
        #expect(AgentContext(files: [big]).attachmentProblem == .tooLarge(name: "big.png"))
    }

    @Test func theLimitsRefuseTheMessage() async throws {
        let env = try await Env(files: vaultFiles)
        let session = env.session(provider: ScriptedProvider([ScriptedProvider.reply("ok")]))
        let many = (0...AgentFile.maxCount).map { textFile("f\($0).txt") }
        await #expect(throws: AgentError.attachment(.tooMany)) {
            _ = try await collect(await session.send("x", context: AgentContext(files: many)))
        }
    }

    @Test func claudeSendsImagesAndDocumentsAsBase64Blocks() async throws {
        let transport = MockTransport([.response(status: 200, chunks: Stream.text(["x"]))])
        let message = AgentMessage(
            role: .user,
            content: [
                .image(mimeType: "image/png", data: png),
                .document(name: "r.pdf", mimeType: "application/pdf", data: pdf),
                .text("Look"),
            ])
        let request = ProviderRequest(system: "", messages: [message], tools: [], maxOutputTokens: 16)
        _ = try await collect(claude(transport).respond(to: request))
        let sent = try #require(transport.requests.first)
        let body = try #require(JSONValue.parse(sent.body))
        let blocks = try #require(body["messages"]?.arrayValue?.first?["content"]?.arrayValue)
        #expect(blocks[0]["type"]?.stringValue == "image")
        #expect(blocks[0]["source"]?["type"]?.stringValue == "base64")
        #expect(blocks[0]["source"]?["media_type"]?.stringValue == "image/png")
        #expect(blocks[0]["source"]?["data"]?.stringValue == png.base64EncodedString())
        #expect(blocks[1]["type"]?.stringValue == "document")
        #expect(blocks[1]["title"]?.stringValue == "r.pdf")
        #expect(blocks[1]["source"]?["media_type"]?.stringValue == "application/pdf")
        #expect(blocks[2]["text"]?.stringValue == "Look")
        #expect(
            ClaudeProvider(
                configuration: ClaudeConfiguration(model: "m"), secrets: InMemorySecretStore([:]), transport: transport,
                sleep: { _ in }
            ).acceptsBinaryAttachments)
    }
}

@Suite("Attached files: an ACP agent")
struct AgentFileACPTests {
    @Test func aFileGoesWithItsContentWhenTheAgentTakesEmbeddedResources() async throws {
        let rig = try await ACPHarness.make(files: vaultFiles)
        let context = AgentContext(files: [textFile("todo.txt", "buy milk"), AgentFile(name: "r.pdf", data: pdf)])
        let (blocks, skipped) = rig.client.promptBlocks(text: "x", context: context, acceptsEmbeddedContext: true)
        #expect(skipped.isEmpty)
        #expect(
            blocks == [
                .text("x"), .resourceText(uri: "attachment:///todo.txt", mimeType: "text/plain", text: "buy milk"),
                .resourceBlob(uri: "attachment:///r.pdf", mimeType: "application/pdf", data: pdf),
            ])
        #expect(
            blocks[1].json
                == .object([
                    "type": "resource",
                    "resource": .object(["uri": "attachment:///todo.txt", "mimeType": "text/plain", "text": "buy milk"]
                    ),
                ]))
        #expect(blocks[2].json["resource"]?["blob"]?.stringValue == pdf.base64EncodedString())
        // The name is not a path: nothing of the device goes out.
        #expect(!"\(blocks)".contains("/Users"))
        await rig.client.shutdown()
    }

    @Test func withoutEmbeddedResourcesAFileOfTheDiskIsALinkAndOneWithoutAFileIsReported() async throws {
        let rig = try await ACPHarness.make(files: vaultFiles)
        let chosen = URL(fileURLWithPath: "/tmp/elsewhere/report.pdf")
        let context = AgentContext(files: [
            AgentFile(name: "report.pdf", data: pdf, source: chosen), AgentFile(name: "pasted.pdf", data: pdf),
        ])
        let (blocks, skipped) = rig.client.promptBlocks(text: "x", context: context)
        #expect(
            blocks == [
                .text("x"), .resourceLink(uri: chosen.absoluteString, name: "report.pdf", mimeType: "application/pdf"),
            ])
        #expect(skipped == ["pasted.pdf"])
        await rig.client.shutdown()
    }

    @Test func aFileOfTheVaultIsALinkLikeAnAttachedNoteAndTheRulesApply() async throws {
        let rig = try await ACPHarness.make(files: vaultFiles, excluded: ["Personal"])
        let root = rig.env.vault.rootURL
        let report = AgentFile(name: "Report.pdf", data: pdf, source: root.appendingPathComponent("Docs/Report.pdf"))
        let hidden = textFile("Hidden.txt", source: root.appendingPathComponent("Personal/Hidden.txt"))
        let locked = textFile("Locked.txt", source: root.appendingPathComponent("Docs/Locked.txt"))
        let (blocks, skipped) = rig.client.promptBlocks(
            text: "x", context: AgentContext(files: [report, hidden, locked]), acceptsEmbeddedContext: true)
        let url = root.standardizedFileURL.appendingPathComponent("Docs/Report.pdf")
        #expect(
            blocks == [
                .text("x"), .resourceLink(uri: url.absoluteString, name: "Report.pdf", mimeType: "application/pdf"),
            ])
        #expect(skipped == ["Hidden.txt", "Locked.txt"])
        await rig.client.shutdown()
    }

    @Test func aRemoteAgentNeverGetsALocalPath() async throws {
        let rig = try await ACPHarness.make(files: vaultFiles, isRemote: true)
        let chosen = URL(fileURLWithPath: "/tmp/elsewhere/report.pdf")
        let context = AgentContext(files: [AgentFile(name: "report.pdf", data: pdf, source: chosen)])
        let (none, skipped) = rig.client.promptBlocks(text: "x", context: context)
        #expect(none == [.text("x")])
        #expect(skipped == ["report.pdf"])
        let (embedded, _) = rig.client.promptBlocks(text: "x", context: context, acceptsEmbeddedContext: true)
        #expect(embedded.count == 2)
        #expect(!"\(embedded)".contains("/tmp"))
        await rig.client.shutdown()
    }

    @Test func theAgentReceivesTheResourceOnTheWire() async throws {
        let rig = try await ACPHarness.make(
            files: vaultFiles,
            other: { agent, method, id, _ in
                if method == "session/prompt" { await agent.reply(id, ["stopReason": "end_turn"]) }
            })
        let session = try await rig.openSession()
        let context = AgentContext(files: [textFile("todo.txt", "buy milk")])
        let (blocks, _) = rig.client.promptBlocks(text: "Read", context: context, acceptsEmbeddedContext: true)
        _ = try await rig.client.prompt(session: session, blocks)
        let prompt = try #require(await rig.agent.requests("session/prompt").first?["params"]?["prompt"]?.arrayValue)
        #expect(prompt[1]["type"]?.stringValue == "resource")
        #expect(prompt[1]["resource"]?["text"]?.stringValue == "buy milk")
        await rig.client.shutdown()
    }
}
