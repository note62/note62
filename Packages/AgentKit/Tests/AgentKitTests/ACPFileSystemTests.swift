import Foundation
import Testing
import VaultKit

@testable import AgentKit

private func readRequest(_ rig: ACPHarness, _ path: String, line: Int? = nil, limit: Int? = nil) async -> JSONValue {
    var params: [String: JSONValue] = ["sessionId": "sess-1", "path": .string(path)]
    if let line { params["line"] = .int(line) }
    if let limit { params["limit"] = .int(limit) }
    return await rig.agent.call("fs/read_text_file", .object(params))
}

func writeRequest(_ rig: ACPHarness, _ path: String, _ content: String) async -> JSONValue {
    await rig.agent.call(
        "fs/write_text_file", ["sessionId": "sess-1", "path": .string(path), "content": .string(content)])
}

private let vaultFiles = [
    "Plan.md": "one\ntwo\nthree\n",
    "Notes/Idea.md": "# Idea\n",
    "Personal/Diary.md": "private\n",
    "Secret.md.n62lock": "N62LOCK 1\n{}\nAAAA\n",
    "data.txt": "plain\n",
    ".note62/state.md": "internal\n",
]

@Suite("ACP fs/read_text_file")
struct ACPReadTests {
    private func harness() async throws -> ACPHarness {
        let rig = try await ACPHarness.make(files: vaultFiles, excluded: ["Personal"])
        _ = try await rig.openSession()
        return rig
    }

    @Test func readsANoteThroughTheVault() async throws {
        let rig = try await harness()
        let response = await readRequest(rig, rig.path("Notes/Idea.md"))
        #expect(response["result"]?["content"]?.stringValue == "# Idea\n")
        await rig.client.shutdown()
    }

    @Test func linesAndLimit() async throws {
        let rig = try await harness()
        let path = rig.path("Plan.md")
        #expect(await readRequest(rig, path, line: 2)["result"]?["content"]?.stringValue == "two\nthree\n")
        #expect(await readRequest(rig, path, line: 2, limit: 1)["result"]?["content"]?.stringValue == "two\n")
        #expect(await readRequest(rig, path, limit: 2)["result"]?["content"]?.stringValue == "one\ntwo\n")
        #expect(await readRequest(rig, path, line: 3, limit: 5)["result"]?["content"]?.stringValue == "three\n")
        // A huge limit of the agent must not overflow the arithmetic (it would crash the application).
        #expect(
            await readRequest(rig, path, line: 2, limit: Int.max)["result"]?["content"]?.stringValue == "two\nthree\n")
        #expect(await readRequest(rig, path, line: 9)["result"]?["content"]?.stringValue == "")
        #expect(await readRequest(rig, path, line: 0)["error"]?["code"]?.intValue == ACPErrorCode.invalidParams)
        await rig.client.shutdown()
    }

    @Test func linesOfANoteWithWindowsLineEndings() async throws {
        let rig = try await ACPHarness.make(files: ["Dos.md": "one\r\ntwo\r\nthree\r\n"])
        _ = try await rig.openSession()
        // The file really has CRLF line ends on the disk.
        #expect(try rig.env.read("Dos.md").contains("\r\n"))
        let path = rig.path("Dos.md")
        #expect(await readRequest(rig, path, line: 2)["result"]?["content"]?.stringValue == "two\nthree\n")
        #expect(await readRequest(rig, path, line: 2, limit: 1)["result"]?["content"]?.stringValue == "two\n")
        #expect(await readRequest(rig, path, limit: 1)["result"]?["content"]?.stringValue == "one\n")
        await rig.client.shutdown()
    }

    @Test func refusesEverythingOutsideTheVault() async throws {
        let rig = try await harness()
        let root = rig.env.vault.rootURL.standardizedFileURL.path
        for path in [
            "/etc/hosts", "\(root)/../outside.md", "\(root)/Notes/../../outside.md", "\(root)/./Plan.md", "Plan.md",
            "relative/Plan.md", root, "\(root)evil/Plan.md", "",
        ] {
            let response = await readRequest(rig, path)
            #expect(response["error"]?["code"]?.intValue == ACPErrorCode.invalidParams, "\(path) should be refused")
            #expect(response["result"] == nil)
        }
        await rig.client.shutdown()
    }

    @Test func hiddenExcludedLockedAndMissingNotesAreRefused() async throws {
        let rig = try await harness()
        for path in [".note62/state.md", "Personal/Diary.md", "Missing.md"] {
            let response = await readRequest(rig, rig.path(path))
            #expect(response["error"]?["code"]?.intValue == ACPErrorCode.resourceNotFound, "\(path)")
            // Not distinguishable from a missing file.
            #expect(response["error"]?["message"]?.stringValue?.contains("not found") == true, "\(path)")
        }
        let locked = await readRequest(rig, rig.path("Secret.md.n62lock"))
        #expect(locked["error"] != nil)
        #expect(!locked.text.contains("N62LOCK"))
        await rig.client.shutdown()
    }

    @Test func anyTextFileOfTheVaultIsRead() async throws {
        let rig = try await harness()
        let plain = await readRequest(rig, rig.path("data.txt"))
        #expect(plain["result"]?["content"]?.stringValue == "plain\n")
        await rig.client.shutdown()
    }

    @Test func aLockedPayloadUnderAMarkdownNameIsNotRead() async throws {
        let rig = try await ACPHarness.make(files: ["Hidden.md": "N62LOCK 1\n{}\nAAAA\n"])
        _ = try await rig.openSession()
        let response = await readRequest(rig, rig.path("Hidden.md"))
        #expect(response["error"] != nil)
        #expect(!response.text.contains("AAAA"))
        await rig.client.shutdown()
    }

    @Test func aSessionIsRequired() async throws {
        let rig = try await harness()
        let response = await rig.agent.call(
            "fs/read_text_file", ["sessionId": "other", "path": .string(rig.path("Plan.md"))])
        #expect(response["error"]?["code"]?.intValue == ACPErrorCode.invalidParams)
        await rig.client.shutdown()
    }
}

@Suite("ACP fs/write_text_file")
struct ACPWriteTests {
    private func harness() async throws -> ACPHarness {
        let rig = try await ACPHarness.make(files: vaultFiles, excluded: ["Personal"])
        _ = try await rig.openSession()
        return rig
    }

    @Test func aWriteGoesStraightToTheNote() async throws {
        let rig = try await harness()
        let response = await writeRequest(rig, rig.path("Plan.md"), "one\nTWO\nthree\n")
        #expect(response["error"] == nil && response["result"] != nil)
        #expect(try rig.env.read("Plan.md") == "one\nTWO\nthree\n")
        await rig.client.shutdown()
    }

    @Test func aWriteAfterStopIsRefused() async throws {
        let rig = try await ACPHarness.make(files: vaultFiles, excluded: ["Personal"])
        let session = try await rig.openSession()
        let turn = Task { try await rig.client.prompt(session: session, [.text("go")]) }
        await eventually("prompt at the agent") { await rig.agent.requests("session/prompt").count == 1 }
        await rig.client.cancel(session: session)
        #expect(await writeRequest(rig, rig.path("Plan.md"), "late\n")["error"] != nil)
        #expect(try rig.env.read("Plan.md") == "one\ntwo\nthree\n")
        turn.cancel()
        _ = try? await turn.value
        await rig.client.shutdown()
    }

    @Test func aLockedPayloadUnderAMarkdownNameIsNotReplaced() async throws {
        let locked = "N62LOCK 1\n{}\nAAAA\n"
        let rig = try await ACPHarness.make(files: ["Hidden.md": locked, "Bom.md": "\u{FEFF}" + locked])
        _ = try await rig.openSession()
        #expect(await writeRequest(rig, rig.path("Hidden.md"), "overwritten\n")["error"] != nil)
        #expect(await writeRequest(rig, rig.path("Bom.md"), "overwritten\n")["error"] != nil)
        #expect(try rig.env.read("Hidden.md") == locked)
        await rig.client.shutdown()
    }

    @Test func aNewNoteAndItsFoldersAreCreated() async throws {
        let rig = try await harness()
        let response = await writeRequest(rig, rig.path("Deep/Er/New.md"), "# New\n")
        #expect(response["error"] == nil)
        #expect(try rig.env.read("Deep/Er/New.md") == "# New\n")
        await rig.client.shutdown()
    }

    @Test func anyTextFileOfTheVaultCanBeWritten() async throws {
        let rig = try await harness()
        #expect(await writeRequest(rig, rig.path("data.txt"), "changed\n")["error"] == nil)
        #expect(try rig.env.read("data.txt") == "changed\n")
        await rig.client.shutdown()
    }

    @Test func aLargeWriteIsNotRefused() async throws {
        let rig = try await harness()
        let text = String(repeating: "line\n", count: 200_000)
        #expect(await writeRequest(rig, rig.path("Big.md"), text)["error"] == nil)
        #expect(try rig.env.read("Big.md").count == text.count)
        await rig.client.shutdown()
    }

    @Test func noProposalAndNoQuestionIsMade() async throws {
        let rig = try await harness()
        _ = await writeRequest(rig, rig.path("Plan.md"), "changed\n")
        #expect(await rig.env.proposals.proposals.isEmpty)
        #expect(await rig.log.diagnostics().isEmpty)
        await rig.client.shutdown()
    }

    @Test func whatLeavesTheVaultOrHidesInItIsNotWritten() async throws {
        let rig = try await harness()
        let root = rig.env.vault.rootURL.standardizedFileURL.path
        let forbidden = [
            "/tmp/outside.md", "\(root)/../outside.md", "relative.md", "\(root)/.note62/new.md",
            "\(root)/Personal/New.md", "\(root)/Personal/Diary.md", "\(root)/Secret.md.n62lock",
            "\(root)/Notes/Idea.md/../Plan.md",
        ]
        for path in forbidden {
            let response = await writeRequest(rig, path, "evil\n")
            #expect(response["error"]?["code"]?.intValue == ACPErrorCode.invalidParams, "\(path) should be refused")
        }
        #expect(try rig.env.read("Personal/Diary.md") == "private\n")
        #expect(!rig.env.exists("Personal/New.md") && !rig.env.exists(".note62/new.md"))
        await rig.client.shutdown()
    }

    @Test func aSessionIsRequired() async throws {
        let rig = try await harness()
        let response = await rig.agent.call(
            "fs/write_text_file", ["sessionId": "other", "path": .string(rig.path("Plan.md")), "content": "x"])
        #expect(response["error"]?["code"]?.intValue == ACPErrorCode.invalidParams)
        #expect(try rig.env.read("Plan.md") == "one\ntwo\nthree\n")
        await rig.client.shutdown()
    }
}

@Suite("ACP prompt context")
struct ACPPromptBlocksTests {
    @Test func linksNotesAndLeavesOutWhatTheAgentMustNotSee() async throws {
        let rig = try await ACPHarness.make(files: vaultFiles, excluded: ["Personal"])
        let context = AgentContext(
            currentNote: "Plan.md",
            selection: AgentContext.Selection(path: "Plan.md", text: "one\ntwo"),
            attachedNotes: ["Plan.md", "Notes/Idea.md", "Secret.md.n62lock", "Personal/Diary.md", "../outside.md"])
        let (blocks, skipped) = rig.client.promptBlocks(text: "Summarize", context: context)

        let root = rig.env.vault.rootURL.standardizedFileURL
        #expect(blocks.count == 4)
        #expect(blocks[0] == .text("Summarize"))
        #expect(blocks[1] == .text("Selected text from Plan.md:\n\n> one\n> two"))
        #expect(
            blocks[2]
                == .resourceLink(
                    uri: root.appendingPathComponent("Plan.md").absoluteString, name: "Plan.md",
                    mimeType: "text/markdown"))
        #expect(
            blocks[3]
                == .resourceLink(
                    uri: root.appendingPathComponent("Notes/Idea.md").absoluteString, name: "Idea.md",
                    mimeType: "text/markdown"))
        #expect(skipped == ["Secret.md.n62lock", "Personal/Diary.md", "../outside.md"])
        #expect(!blocks.map { "\($0)" }.joined().contains("private"))
        await rig.client.shutdown()
    }

    @Test func aNoteThatIsLockedMeanwhileIsNotSent() async throws {
        // The plaintext files are gone (the notes were locked after the context was captured): only the locked
        // files are left, and the cached text of the selection must not reach the agent.
        let rig = try await ACPHarness.make(files: vaultFiles.merging(["Gone.md.n62lock": "N62LOCK 1\n"]) { $1 })
        let context = AgentContext(
            currentNote: "Gone.md", selection: AgentContext.Selection(path: "Gone.md", text: "private text"),
            attachedNotes: ["Plan.md"])
        let (blocks, skipped) = rig.client.promptBlocks(text: "x", context: context)
        #expect(skipped == ["Gone.md", "Gone.md"])
        #expect(blocks.count == 2)
        #expect(!blocks.map { "\($0)" }.joined().contains("private text"))
        await rig.client.shutdown()
    }

    @Test func aSelectionFromAHiddenNoteIsDropped() async throws {
        let rig = try await ACPHarness.make(files: vaultFiles, excluded: ["Personal"])
        let context = AgentContext(selection: AgentContext.Selection(path: "Personal/Diary.md", text: "private"))
        let (blocks, skipped) = rig.client.promptBlocks(text: "x", context: context)
        #expect(blocks == [.text("x")])
        #expect(skipped == ["Personal/Diary.md"])
        await rig.client.shutdown()
    }
}
