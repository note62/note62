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
        let plain = await readRequest(rig, rig.path("data.txt"))
        #expect(plain["error"] != nil)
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

    private func proposal(_ rig: ACPHarness) async throws -> EditProposal {
        await eventually("proposal event") { await rig.log.proposals().count == 1 }
        return try #require(await rig.log.proposals().first)
    }

    @Test func aWriteToAnExistingNoteLargerThanTheReadLimitIsRefused() async throws {
        // The file is refused before it is read in full (the read of the vault is bounded by the limit).
        let rig = try await ACPHarness.make(
            files: ["Big.md": String(repeating: "abcd ", count: 100)], maxReadBytes: 100)
        _ = try await rig.openSession()
        let response = await writeRequest(rig, rig.path("Big.md"), "small\n")
        #expect(response["error"]?["code"]?.intValue == ACPErrorCode.invalidParams)
        #expect(await rig.log.proposals().isEmpty)
        await rig.client.shutdown()
    }

    @Test func theReadLevelRefusesEveryWriteAndMakesNoProposal() async throws {
        let rig = try await ACPHarness.make(files: vaultFiles, allowsWrites: false)
        _ = try await rig.openSession()
        let response = await writeRequest(rig, rig.path("Plan.md"), "one\nTWO\nthree\n")
        #expect(response["error"]?["code"]?.intValue == ACPErrorCode.invalidParams)
        #expect(response["error"]?["message"]?.stringValue?.contains("turned off") == true)
        #expect(await rig.log.proposals().isEmpty)
        #expect(try rig.env.read("Plan.md") == "one\ntwo\nthree\n")
        // Reading still works.
        #expect(await readRequest(rig, rig.path("Plan.md"))["result"]?["content"]?.stringValue == "one\ntwo\nthree\n")
        await rig.client.shutdown()
    }

    @Test func aWriteBecomesAProposalAndWaitsForApproval() async throws {
        let rig = try await harness()
        let request = Task { await writeRequest(rig, rig.path("Plan.md"), "one\nTWO\nthree\n") }

        let proposal = try await proposal(rig)
        #expect(proposal.kind == .edit && proposal.path == "Plan.md" && proposal.status == .pending)
        #expect(proposal.baseText == "one\ntwo\nthree\n" && proposal.proposedText == "one\nTWO\nthree\n")
        #expect(proposal.diff.contains(DiffLine(kind: .added, text: "TWO")))
        #expect(proposal.diff.contains(DiffLine(kind: .removed, text: "two")))
        // Nothing on the disk, and the agent has no answer yet.
        #expect(try rig.env.read("Plan.md") == "one\ntwo\nthree\n")
        try await Task.sleep(for: .milliseconds(100))
        #expect(await rig.agent.responses().isEmpty)
        #expect(await rig.env.proposals.pending.count == 1)

        try await rig.env.proposals.approve(id: proposal.id)
        let response = await request.value
        #expect(response["result"] == [:])
        #expect(try rig.env.read("Plan.md") == "one\nTWO\nthree\n")
        await rig.client.shutdown()
    }

    @Test func theUserMayEditTheProposalBeforeApproving() async throws {
        let rig = try await harness()
        let request = Task { await writeRequest(rig, rig.path("Plan.md"), "agent version\n") }
        let proposal = try await proposal(rig)
        try await rig.env.proposals.approve(id: proposal.id, editedText: "my version\n")
        #expect(await request.value["result"] == [:])
        #expect(try rig.env.read("Plan.md") == "my version\n")
        await rig.client.shutdown()
    }

    @Test func rejectionIsAnErrorForTheAgentAndWritesNothing() async throws {
        let rig = try await harness()
        let request = Task { await writeRequest(rig, rig.path("Plan.md"), "changed\n") }
        let proposal = try await proposal(rig)
        try await rig.env.proposals.reject(id: proposal.id)
        let response = await request.value
        #expect(response["error"]?["message"]?.stringValue == "The user rejected the change.")
        #expect(response["result"] == nil)
        #expect(try rig.env.read("Plan.md") == "one\ntwo\nthree\n")
        await rig.client.shutdown()
    }

    @Test func aNewNoteIsAProposalToCreateIt() async throws {
        let rig = try await harness()
        let request = Task { await writeRequest(rig, rig.path("Ideas/New.md"), "# New\r\n") }
        let proposal = try await proposal(rig)
        #expect(proposal.kind == .create && proposal.baseText.isEmpty && proposal.proposedText == "# New\n")
        #expect(!rig.env.exists("Ideas/New.md"))
        try await rig.env.proposals.approve(id: proposal.id)
        #expect(await request.value["result"] == [:])
        #expect(try rig.env.read("Ideas/New.md") == "# New\n")
        await rig.client.shutdown()
    }

    @Test func aNoteThatChangedMeanwhileIsNotOverwritten() async throws {
        let rig = try await harness()
        let request = Task { await writeRequest(rig, rig.path("Plan.md"), "agent\n") }
        let proposal = try await proposal(rig)
        try rig.env.write("Plan.md", "edited by the user\n")
        await #expect(throws: ProposalError.self) { try await rig.env.proposals.approve(id: proposal.id) }
        let response = await request.value
        #expect(response["error"]?["message"]?.stringValue?.contains("changed meanwhile") == true)
        #expect(try rig.env.read("Plan.md") == "edited by the user\n")
        await rig.client.shutdown()
    }

    @Test func writingTheSameContentNeedsNoApproval() async throws {
        let rig = try await harness()
        let response = await writeRequest(rig, rig.path("Plan.md"), "one\r\ntwo\r\nthree")
        #expect(response["result"] == [:])
        #expect(await rig.env.proposals.proposals.isEmpty)
        #expect(await rig.log.proposals().isEmpty)
        await rig.client.shutdown()
    }

    @Test func nothingForbiddenBecomesAProposalOrAFile() async throws {
        let rig = try await harness()
        let root = rig.env.vault.rootURL.standardizedFileURL.path
        let forbidden = [
            "/tmp/outside.md", "\(root)/../outside.md", "relative.md", "\(root)/.note62/new.md",
            "\(root)/Personal/New.md", "\(root)/Personal/Diary.md", "\(root)/Secret.md.n62lock", "\(root)/data.txt",
            "\(root)/script.sh", "\(root)/Notes/Idea.md/../Plan.md",
        ]
        for path in forbidden {
            let response = await writeRequest(rig, path, "evil\n")
            #expect(response["error"]?["code"]?.intValue == ACPErrorCode.invalidParams, "\(path) should be refused")
        }
        #expect(await rig.env.proposals.proposals.isEmpty)
        #expect(await rig.log.proposals().isEmpty)
        #expect(try rig.env.read("data.txt") == "plain\n")
        #expect(try rig.env.read("Personal/Diary.md") == "private\n")
        #expect(!rig.env.exists("script.sh") && !rig.env.exists("Personal/New.md") && !rig.env.exists(".note62/new.md"))
        await rig.client.shutdown()
    }

    @Test func aLockedPayloadUnderAMarkdownNameIsNotReplaced() async throws {
        let rig = try await ACPHarness.make(files: ["Hidden.md": "N62LOCK 1\n{}\nAAAA\n"])
        _ = try await rig.openSession()
        let response = await writeRequest(rig, rig.path("Hidden.md"), "overwritten\n")
        #expect(response["error"] != nil)
        #expect(await rig.env.proposals.proposals.isEmpty)
        await rig.client.shutdown()
    }

    @Test func cancellingTheTurnRejectsTheWaitingWrite() async throws {
        let answer = Holder<JSONValue>()
        let planPath = Holder<String>()
        let rig = try await ACPHarness.make(files: vaultFiles) { agent, method, id, _ in
            guard method == "session/prompt" else { return }
            await answer.set(
                await agent.call(
                    "fs/write_text_file",
                    ["sessionId": "sess-1", "path": .string(await planPath.value ?? ""), "content": "agent\n"]))
            await agent.reply(id, ["stopReason": "cancelled"])
        }
        await planPath.set(rig.path("Plan.md"))
        let session = try await rig.openSession()
        let turn = Task { try await rig.client.prompt(session: session, [.text("write")]) }
        let proposal = try await proposal(rig)

        turn.cancel()
        #expect(try await turn.value == .cancelled)
        #expect(await rig.env.proposals.proposal(id: proposal.id)?.status == .rejected)
        #expect(await answer.value?["error"] != nil)
        #expect(try rig.env.read("Plan.md") == "one\ntwo\nthree\n")

        // A write that comes after the cancel is refused at once.
        let late = await writeRequest(rig, rig.path("Plan.md"), "late\n")
        #expect(late["error"]?["code"]?.intValue == ACPErrorCode.requestCancelled)
        await rig.client.shutdown()
    }

    @Test func aProposalMadeWhileTheConnectionEndsIsRejected() async throws {
        let rig = try await harness()
        let client = rig.client
        // The connection ends right after the proposal was made, before the client registered it.
        await client.setAfterProposalCreated { await client.shutdown() }
        // No answer comes back: the connection is gone.
        let request = Task { await writeRequest(rig, rig.path("Plan.md"), "agent\n") }
        defer { request.cancel() }
        await eventually("proposal rejected") {
            let all = await rig.env.proposals.proposals
            return all.count == 1 && all[0].status == .rejected
        }
        #expect(await rig.log.proposals().isEmpty)
        #expect(try rig.env.read("Plan.md") == "one\ntwo\nthree\n")
    }

    @Test func aCrashRejectsTheWaitingProposal() async throws {
        let rig = try await harness()
        let turn = Task { try await rig.client.prompt(session: "sess-1", [.text("write")]) }
        _ = turn
        let request = Task { await writeRequest(rig, rig.path("Plan.md"), "agent\n") }
        let proposal = try await proposal(rig)
        await rig.agent.crash()
        await eventually("proposal rejected") { await rig.env.proposals.proposal(id: proposal.id)?.status == .rejected }
        await eventually("disconnected event") { await rig.log.disconnection() != nil }
        request.cancel()
        #expect(try rig.env.read("Plan.md") == "one\ntwo\nthree\n")
    }

    @Test func aCrashRejectsAProposalWhoseWaitingWriteWasCancelledFirst() async throws {
        let rig = try await harness()
        let turn = Task { try await rig.client.prompt(session: "sess-1", [.text("write")]) }
        _ = turn
        let request = Task { await writeRequest(rig, rig.path("Plan.md"), "agent\n") }
        defer { request.cancel() }
        let proposal = try await proposal(rig)
        // The connection cancels the handler of the write before it handles its own end; the handler must not take the
        // proposal out of the session in that time, or nothing rejects it.
        await rig.client.setBeforeConnectionEnded { try? await Task.sleep(for: .milliseconds(300)) }
        await rig.agent.crash()
        await eventually("disconnected event") { await rig.log.disconnection() != nil }
        #expect(await rig.env.proposals.proposal(id: proposal.id)?.status == .rejected)
    }

    @Test func theProposalIsRejectedBeforeTheDisconnectIsAnnounced() async throws {
        let rig = try await harness()
        let request = Task { await writeRequest(rig, rig.path("Plan.md"), "agent\n") }
        defer { request.cancel() }
        let proposal = try await proposal(rig)
        // Whoever sees the disconnect must already see the proposal settled.
        let store = rig.env.proposals
        let id = proposal.id
        // The rejection is slow: an end that announced the disconnect first would show the proposal still pending.
        await store.setBeforeReject { try? await Task.sleep(for: .milliseconds(200)) }
        await rig.log.snapshotAtDisconnect { [await store.proposal(id: id)?.status] }
        await rig.agent.crash()
        await eventually("disconnected event") { await rig.log.disconnection() != nil }
        #expect(await rig.log.statesAtDisconnect == [.rejected])
    }
}

@Suite("ACP changes outside the protocol")
struct ACPExternalChangeTests {
    private func runningTurn(_ rig: ACPHarness, _ session: String) async -> Task<ACPStopReason, any Error> {
        let turn = Task { try await rig.client.prompt(session: session, [.text("work")]) }
        await eventually("prompt at the agent") { await rig.agent.requests("session/prompt").count == 1 }
        return turn
    }

    @Test func changesDuringATurnAreReported() async throws {
        let rig = try await ACPHarness.make(files: ["Plan.md": "one\n"], cancelGrace: .milliseconds(50))
        let session = try await rig.openSession()
        let turn = await runningTurn(rig, session)

        await rig.client.vaultDidChange([.changed("Plan.md"), .subtreeChanged("Notes")])
        await rig.client.vaultDidChange([.rescan])
        await eventually("two events") { await rig.log.externalChanges().count == 2 }
        #expect(
            await rig.log.externalChanges()
                == [
                    ACPExternalChange(paths: ["Plan.md", "Notes"], needsRescan: false),
                    ACPExternalChange(paths: [], needsRescan: true),
                ])
        turn.cancel()
        _ = try? await turn.value
        await rig.client.shutdown()
    }

    @Test func changesBetweenTurnsAreTheUsersOwn() async throws {
        let rig = try await ACPHarness.make(files: ["Plan.md": "one\n"], cancelGrace: .milliseconds(50))
        _ = try await rig.openSession()
        await rig.client.vaultDidChange([.changed("Plan.md")])
        try await Task.sleep(for: .milliseconds(100))
        #expect(await rig.log.externalChanges().isEmpty)
        await rig.client.shutdown()
    }

    @Test func anApprovedWriteOfTheAgentIsNotAnOutsideChange() async throws {
        let rig = try await ACPHarness.make(files: ["Plan.md": "one\n"], cancelGrace: .milliseconds(50))
        let session = try await rig.openSession()
        let turn = await runningTurn(rig, session)

        let write = Task { await writeRequest(rig, rig.path("Plan.md"), "two\n") }
        await eventually("proposal") { await rig.log.proposals().count == 1 }
        let proposal = try #require(await rig.log.proposals().first)
        try await rig.env.proposals.approve(id: proposal.id)
        #expect(await write.value["result"] == [:])

        // The watcher reports our own write: ignored. A different change of the same note is reported.
        await rig.client.vaultDidChange([.changed("Plan.md")])
        try rig.env.write("Plan.md", "three, by someone else\n")
        await rig.client.vaultDidChange([.changed("Plan.md")])
        await eventually("one event") { await rig.log.externalChanges().count == 1 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await rig.log.externalChanges().count == 1)
        turn.cancel()
        _ = try? await turn.value
        await rig.client.shutdown()
    }
}

@Suite("ACP own writes")
struct ACPOwnWriteTests {
    @Test func anEarlierApprovedTextIsNoLongerAnOwnWriteOnceTheNoteChanged() async throws {
        let rig = try await ACPHarness.make(files: ["Plan.md": "one\n"], cancelGrace: .milliseconds(50))
        let session = try await rig.openSession()
        let write = Task { await writeRequest(rig, rig.path("Plan.md"), "two\n") }
        await eventually("proposal") { await rig.log.proposals().count == 1 }
        try await rig.env.proposals.approve(id: try #require(await rig.log.proposals().first).id)
        _ = await write.value

        // Between turns the user changes the note; the client learns about it.
        try rig.env.write("Plan.md", "three, by the user\n")
        await rig.client.vaultDidChange([.changed("Plan.md")])

        // In a later turn the agent restores the approved text with its own tools: not an approved write.
        let turn = Task { try await rig.client.prompt(session: session, [.text("work")]) }
        await eventually("prompt at the agent") { await rig.agent.requests("session/prompt").count == 1 }
        try rig.env.write("Plan.md", "two\n")
        await rig.client.vaultDidChange([.changed("Plan.md")])
        await eventually("outside change") { await rig.log.externalChanges().count == 1 }
        turn.cancel()
        _ = try? await turn.value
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
