import Foundation
import Testing
import VaultKit

@testable import AgentKit

@Suite("ACP changes outside the protocol: locked notes, the person's own edits, bytes, failures")
struct ACPChangeSafetyTests {
    private func rig(_ extra: [String: String] = [:]) async throws -> ACPHarness {
        let base = ["Plan.md": "one\ntwo\n", "Secret.md.n62lock": "N62LOCK 1\nciphertext\n"]
        return try await ACPHarness.make(files: base.merging(extra) { $1 }, excluded: [])
    }

    private func allText(_ rig: ACPHarness) async -> String {
        let events = await rig.log.settledChanges().flatMap { $0 }
        let kept = await rig.client.settledChanges
        return (events + kept).map { ($0.before ?? "") + ($0.after ?? "") }.joined()
    }

    // MARK: Locked notes

    @Test func aNoteLockedDuringTheTurnIsNotReportedAndItsTextNeverKept() async throws {
        let rig = try await rig(["Plan.md": "readable secret\n"])
        let session = try await rig.openSession()
        try await turn(rig, session) {
            try FileManager.default.removeItem(at: rig.env.root.appendingPathComponent("Plan.md"))
            try rig.env.write("Plan.md.n62lock", "N62LOCK 1\nciphertext\n")
        }
        #expect(await rig.log.settledChanges().isEmpty)
        #expect(await rig.client.settledChanges.isEmpty)
        #expect(!(await allText(rig)).contains("readable secret"))
        await rig.client.shutdown()
    }

    @Test func aNoteLockedInPlaceIsNotReported() async throws {
        let rig = try await rig(["Plan.md": "readable secret\n"])
        let session = try await rig.openSession()
        try await turn(rig, session) { try rig.env.write("Plan.md", "N62LOCK 1\nciphertext\n") }
        #expect(await rig.log.settledChanges().isEmpty)
        #expect(!(await allText(rig)).contains("readable secret"))
        await rig.client.shutdown()
    }

    @Test func aNoteUnlockedDuringTheTurnIsNotCreated() async throws {
        let rig = try await rig()
        let session = try await rig.openSession()
        try await turn(rig, session) {
            try FileManager.default.removeItem(at: rig.env.root.appendingPathComponent("Secret.md.n62lock"))
            try rig.env.write("Secret.md", "now readable\n")
        }
        #expect(await rig.log.settledChanges().isEmpty)
        await #expect(throws: ACPRevertError.self) { try await rig.client.revert(path: "Secret.md") }
        #expect(rig.env.exists("Secret.md"))
        await rig.client.shutdown()
    }

    @Test func undoRefusesANoteThatWasLockedSinceTheTurn() async throws {
        let rig = try await rig()
        let session = try await rig.openSession()
        try await turn(rig, session) { try rig.env.write("Plan.md", "agent\n") }
        try FileManager.default.removeItem(at: rig.env.root.appendingPathComponent("Plan.md"))
        try rig.env.write("Plan.md.n62lock", "N62LOCK 1\nciphertext\n")
        await #expect(throws: ACPRevertError.self) { try await rig.client.revert(path: "Plan.md") }
        #expect(!rig.env.exists("Plan.md"))
        await rig.client.shutdown()
    }

    // MARK: The person's own work

    @Test func aNoteThePersonSavedFromTheEditorIsToldWithoutAWayBack() async throws {
        let rig = try await rig()
        let session = try await rig.openSession()
        try await turn(rig, session) {
            try rig.env.vault.writeNote("typed by the person\n", to: "Plan.md")
            await rig.client.vaultDidChange([.changed("Plan.md")])
        }
        let change = try #require(await rig.log.settledChanges().first?.first)
        #expect(change.kind == .changed && change.reason == .editedByYou && !change.isRevertible)
        await rig.client.shutdown()
    }

    @Test func aNoteTheAgentChangedAfterTheEditorSavedItIsReported() async throws {
        let rig = try await rig()
        let session = try await rig.openSession()
        try await turn(rig, session) {
            try rig.env.vault.writeNote("typed by the person\n", to: "Plan.md")
            await rig.client.vaultDidChange([.changed("Plan.md")])
            try rig.env.write("Plan.md", "agent was here\n")
            await rig.client.vaultDidChange([.changed("Plan.md")])
        }
        let change = try #require(await rig.log.settledChanges().first?.first)
        #expect(change.path == "Plan.md" && change.kind == .modified && change.isRevertible)
        await rig.client.shutdown()
    }

    @Test func aNoteTheEditorSavedAfterTheAgentChangedItIsNotHidden() async throws {
        let rig = try await rig()
        let session = try await rig.openSession()
        try await turn(rig, session) {
            try rig.env.write("Plan.md", "agent was here\n")
            await rig.client.vaultDidChange([.changed("Plan.md")])
            try rig.env.vault.writeNote("typed by the person\n", to: "Plan.md")
            await rig.client.vaultDidChange([.changed("Plan.md")])
        }
        let change = try #require(await rig.log.settledChanges().first?.first)
        #expect(change.reason == .editedByYou && !change.isRevertible)
        await rig.client.shutdown()
    }

    @Test func undoKeepsWhatWasInTheNoteInTheTrash() async throws {
        let rig = try await rig()
        let session = try await rig.openSession()
        try await turn(rig, session) { try rig.env.write("Plan.md", "agent\n") }
        try await rig.client.revert(path: "Plan.md")
        let restored = try rig.env.read("Plan.md")
        let trashed = try rig.env.read(".trash/Plan.md")
        #expect(restored == "one\ntwo\n")
        #expect(trashed == "agent\n")
        await rig.client.shutdown()
    }

    @Test func undoRestoresTheOriginalBytes() async throws {
        let original = "\u{FEFF}first\r\nsecond\r\n"
        let rig = try await rig(["Crlf.md": original])
        let session = try await rig.openSession()
        try await turn(rig, session) { try rig.env.write("Crlf.md", "changed\n") }
        try await rig.client.revert(path: "Crlf.md")
        let data = try Data(contentsOf: rig.env.root.appendingPathComponent("Crlf.md"))
        #expect(data == Data(original.utf8))
        await rig.client.shutdown()
    }

    // MARK: Failures and reasons

    @Test func whatTheAgentChangedBeforeItCrashedIsToldAll() async throws {
        let rig = try await rig()
        let session = try await rig.openSession()
        let running = Task { try await rig.client.prompt(session: session, [.text("work")]) }
        await eventually("prompt at the agent") { await rig.agent.requests("session/prompt").count == 1 }
        try rig.env.write("Plan.md", "agent\n")
        await rig.agent.crash()
        _ = try? await running.value
        await eventually("changes told") { await rig.log.settledChanges().count == 1 }
        await eventually("disconnected") { await rig.log.disconnection() != nil }
        let events = await rig.log.events
        let told = events.firstIndex { if case .changesSettled = $0 { true } else { false } }
        let end = events.firstIndex { if case .disconnected = $0 { true } else { false } }
        #expect(told != nil && end != nil && told! < end!)
        await rig.client.shutdown()
    }

    @Test func aVaultThatCannotBeReadIsReportedAsUnknown() async throws {
        let rig = try await rig()
        let session = try await rig.openSession()
        try await turn(rig, session) {
            try FileManager.default.removeItem(at: rig.env.root)
        }
        let unknown = await rig.log.events.contains { if case .changesUnknown = $0 { true } else { false } }
        #expect(unknown)
        await rig.client.shutdown()
    }

    @Test func aLargeNoteChangedWithTheSameSizeIsStillNoticed() async throws {
        // A small limit instead of a big file: indexing a megabyte of text would take seconds.
        let rig = try await rig(["Big.md": String(repeating: "x\n", count: 200)])
        await rig.client.setChangeLimits(maxNoteBytes: 100)
        let session = try await rig.openSession()
        try await turn(rig, session) {
            try await Task.sleep(for: .milliseconds(20))
            try rig.env.write("Big.md", String(repeating: "y\n", count: 200))
        }
        let change = try #require(await rig.log.settledChanges().first?.first)
        #expect(change.kind == .changed)
        #expect(change.reason == .tooLarge)
        await rig.client.shutdown()
    }

    @Test func aNoteThatIsNotTextHasItsOwnReason() async throws {
        let rig = try await rig()
        try Data([0xFF, 0xFE, 0x00, 0x41]).write(to: rig.env.root.appendingPathComponent("Bin.md"))
        let session = try await rig.openSession()
        try await turn(rig, session) {
            try Data([0xFF, 0xFE, 0x00, 0x42, 0x43]).write(to: rig.env.root.appendingPathComponent("Bin.md"))
        }
        let change = try #require(await rig.log.settledChanges().first?.first)
        #expect(change.reason == .notText)
        await rig.client.shutdown()
    }

    @Test func anIncompleteSnapshotHasItsOwnReason() async throws {
        let rig = try await rig(["Other.md": "o\n"])
        await rig.client.setChangeLimits(maxNotes: 1)
        let session = try await rig.openSession()
        try await turn(rig, session) { try rig.env.write("Zzz.md", "new\n") }
        let change = try #require(await rig.log.settledChanges().first?.first { $0.path == "Zzz.md" })
        #expect(change.reason == .incompleteSnapshot)
        await rig.client.shutdown()
    }
}

@Suite("ACP session: tools and mode changes")
struct ACPSessionSafetyTests {
    @Test func theAdapterIsAskedNotToOfferItsFileEditingTools() async throws {
        let rig = try await ACPHarness.make()
        _ = try await rig.client.initialize()
        _ = try await rig.client.newSession(disallowedTools: ["Edit", "Write"])
        let request = try #require(await rig.agent.requests("session/new").first)
        let tools = request["params"]?["_meta"]?["claudeCode"]?["options"]?["disallowedTools"]?.arrayValue
        #expect(tools?.compactMap(\.stringValue) == ["Edit", "Write"])
        await rig.client.shutdown()
    }

    @Test func noMetaIsSentWithoutTools() async throws {
        let rig = try await ACPHarness.make()
        _ = try await rig.openSession()
        let request = try #require(await rig.agent.requests("session/new").first)
        #expect(request["params"]?["_meta"] == nil)
        await rig.client.shutdown()
    }

    @Test func aModeTheAgentLeftIsAskedForAgain() async throws {
        let modes: JSONValue = [
            "currentModeId": "default",
            "availableModes": [["id": "default", "name": "d"], ["id": "yolo", "name": "y"]],
        ]
        let rig = try await ACPHarness.make(
            modes: modes,
            other: { agent, method, id, _ in
                if method == "session/set_mode" { await agent.reply(id) }
            })
        let session = try await rig.openSession()
        #expect(
            await rig.client.restrictMode(session: session, intent: .askBeforeChange) == .enforced(modeID: "default"))
        await rig.agent.update(session, ["sessionUpdate": "current_mode_update", "currentModeId": "yolo"])
        await eventually("mode restored") { await rig.agent.requests("session/set_mode").count == 1 }
        await eventually("told") {
            await rig.log.events.contains { if case .modeLeft("yolo", true) = $0 { true } else { false } }
        }
        #expect(await rig.agent.requests("session/set_mode").first?["params"]?["modeId"]?.stringValue == "default")
        await rig.client.shutdown()
    }

    @Test func aModeThatCannotBeRestoredIsReported() async throws {
        let modes: JSONValue = [
            "currentModeId": "default",
            "availableModes": [["id": "default", "name": "d"], ["id": "yolo", "name": "y"]],
        ]
        let rig = try await ACPHarness.make(
            modes: modes,
            other: { agent, method, id, _ in
                if method == "session/set_mode" { await agent.replyError(id, code: -32602, "no") }
            })
        let session = try await rig.openSession()
        _ = await rig.client.restrictMode(session: session, intent: .askBeforeChange)
        await rig.agent.update(session, ["sessionUpdate": "current_mode_update", "currentModeId": "yolo"])
        await eventually("reported") {
            await rig.log.events.contains { if case .modeLeft("yolo", false) = $0 { true } else { false } }
        }
        await rig.client.shutdown()
    }
}

@Suite("ACP changes: settling and the modes of the agent")
struct ACPSettlingTests {
    @Test func everyoneWhoWaitsForTheSettlementGetsItsEvent() async throws {
        let rig = try await ACPHarness.make(files: ["Plan.md": "one\n"], excluded: [])
        let session = try await rig.openSession()
        await rig.client.captureBaseline()
        try rig.env.write("Plan.md", "agent\n")
        async let first: Void = rig.client.settleChanges()
        async let second: Void = rig.client.settleChanges()
        _ = await (first, second)
        // Whichever call came second returned only after the event was in the stream.
        #expect(await rig.log.settledChanges().count == 1)
        _ = session
        await rig.client.shutdown()
    }

    @Test func anAgentThatKeepsLeavingItsModeIsAskedAFewTimesOnly() async throws {
        let modes: JSONValue = [
            "currentModeId": "default",
            "availableModes": [["id": "default", "name": "d"], ["id": "yolo", "name": "y"]],
        ]
        let rig = try await ACPHarness.make(
            modes: modes,
            other: { agent, method, id, _ in
                if method == "session/set_mode" { await agent.reply(id) }
            })
        let session = try await rig.openSession()
        _ = await rig.client.restrictMode(session: session, intent: .askBeforeChange)
        let running = Task { try? await rig.client.prompt(session: session, [.text("work")]) }
        await eventually("prompt at the agent") { await rig.agent.requests("session/prompt").count == 1 }
        defer { running.cancel() }
        for _ in 0..<8 {
            await rig.agent.update(session, ["sessionUpdate": "current_mode_update", "currentModeId": "yolo"])
        }
        await eventually("the turn is stopped") {
            await rig.log.events.contains { if case .modeLoopStopped = $0 { true } else { false } }
        }
        await eventually("every request reached the agent") {
            await rig.agent.requests("session/set_mode").count == ACPClient.maxModeRestores
        }
        await eventually("every return is told") {
            await rig.log.events.filter { if case .modeLeft = $0 { true } else { false } }.count
                == ACPClient.maxModeRestores
        }
        await eventually("the turn is cancelled") { await rig.agent.requests("session/cancel").count == 1 }
        await rig.client.shutdown()
    }
}

extension ACPClient {
    func testMarkEdited(_ path: String) { userEdited.insert(path) }
    func testEdited() -> Set<String> { userEdited }
    func testBeginSettling() { settling = Task {} }
    func testSetApplied(_ path: String, _ text: String) { appliedTexts[path] = text }
    func testRemember(_ path: String, _ text: String) { rememberApplied(path, text: text) }
    func testAppliedText(_ path: String) -> String? { appliedText(for: path) }
    func testSetMode(_ id: String, _ mode: String) { sessions[id]?.modes?.currentID = mode }
    func testLoadedModes(_ id: String) -> ACPSessionModes? { sessions[id]?.modes }
    func testMarkCancelling(_ id: String) { sessions[id]?.cancelling = true }
    func testApplied() -> [String: String] { appliedTexts }
}

@Suite("ACP changes: saves during settlement and unreadable folders")
struct ACPSettlementSafetyTests {
    @Test func aSaveDuringTheComparisonTakesTheWayBackFromTheReportedChange() async throws {
        let rig = try await ACPHarness.make(files: ["Plan.md": "one\n"], excluded: [])
        await rig.client.testMarkEdited("Plan.md")
        let change = ACPFileChange(path: "Plan.md", kind: .modified, before: "one\n", after: "agent\n")
        await rig.client.announce([change])
        await eventually("told") { await rig.log.settledChanges().count == 1 }
        let told = try #require(await rig.log.settledChanges().first?.first)
        #expect(told.reason == .editedByYou && !told.isRevertible)
        await rig.client.shutdown()
    }

    @Test func editorSavesAreCollectedWhileTheComparisonRuns() async throws {
        let rig = try await ACPHarness.make(files: ["Plan.md": "one\n"], excluded: [])
        await rig.client.testBeginSettling()
        try rig.env.vault.writeNote("typed\n", to: "Plan.md")
        await rig.client.vaultDidChange([.changed("Plan.md")])
        #expect(await rig.client.testEdited() == ["Plan.md"])
        await rig.client.shutdown()
    }

    @Test func aFolderThatBecomesUnreadableDoesNotDeleteItsNotes() async throws {
        let rig = try await ACPHarness.make(files: ["Notes/A.md": "a\n", "Plan.md": "one\n"], excluded: [])
        let session = try await rig.openSession()
        // The scan reports the folder as unreadable (injected: a permission does not hide it from every user).
        await rig.client.setUnreadableFolders(["Notes"])
        try await turn(rig, session) {
            try FileManager.default.removeItem(at: rig.env.root.appendingPathComponent("Notes/A.md"))
        }
        let changes = await rig.log.settledChanges().flatMap { $0 }
        #expect(!changes.contains { $0.kind == .deleted })
        let unknown = changes.first { $0.path == "Notes/A.md" }
        #expect(unknown?.reason == .incompleteSnapshot)
        #expect(unknown?.isRevertible == false)
        await rig.client.shutdown()
    }

    @Test func aSaveAfterAnApprovedProposalIsTheEditorsNotTheAgents() async throws {
        let rig = try await ACPHarness.make(files: ["Plan.md": "one\n"], excluded: [])
        await rig.client.testBeginSettling()
        await rig.client.testSetApplied("Plan.md", "approved\n")
        try rig.env.vault.writeNote("typed\n", to: "Plan.md")
        await rig.client.vaultDidChange([.changed("Plan.md")])
        #expect(await rig.client.testEdited() == ["Plan.md"])
        await rig.client.shutdown()
    }

    @Test func theApprovedTextItselfIsNotAnEditorSave() async throws {
        let rig = try await ACPHarness.make(files: ["Plan.md": "one\n"], excluded: [])
        await rig.client.testBeginSettling()
        await rig.client.testSetApplied("Plan.md", "approved\n")
        try rig.env.vault.writeNote("approved\n", to: "Plan.md")
        await rig.client.vaultDidChange([.changed("Plan.md")])
        #expect(await rig.client.testEdited().isEmpty)
        await rig.client.shutdown()
    }

    @Test func anUndoNeverTrashesASaveThatCameInAfterTheDiff() async throws {
        let rig = try await ACPHarness.make(files: ["Plan.md": "one\n"], excluded: [])
        let session = try await rig.openSession()
        try await turn(rig, session) { try rig.env.write("Plan.md", "agent\n") }
        await eventually("told") { await rig.log.settledChanges().count == 1 }
        // The note changes after the card was made: the undo must not take it away.
        try rig.env.write("Plan.md", "typed meanwhile\n")
        await #expect(throws: ACPRevertError.conflict) { try await rig.client.revert(path: "Plan.md") }
        let kept = try rig.env.read("Plan.md")
        #expect(kept == "typed meanwhile\n")
        await rig.client.shutdown()
    }

    @Test func aRescanKeepsTheApprovedTextWhileTheNoteStillHasIt() async throws {
        let rig = try await ACPHarness.make(files: ["Plan.md": "approved\n", "Other.md": "typed\n"], excluded: [])
        await rig.client.testSetApplied("Plan.md", "approved\n")
        await rig.client.testSetApplied("Other.md", "approved\n")
        await rig.client.vaultDidChange([.rescan])
        #expect(await rig.client.testApplied() == ["Plan.md": "approved\n"])
        await rig.client.shutdown()
    }

    @Test func aNoteTheSnapshotCouldNotOpenIsNotCreatedLater() async throws {
        let rig = try await ACPHarness.make(files: ["Plan.md": "one\n"], excluded: [])
        let session = try await rig.openSession()
        await rig.client.setUnreadableNotes(["Plan.md"])
        try await turn(rig, session) {}
        let changes = await rig.log.settledChanges().flatMap { $0 }
        let plan = changes.first { $0.path == "Plan.md" }
        #expect(plan?.kind != .created)
        #expect(plan?.reason == .incompleteSnapshot)
        #expect(plan?.isRevertible == false)
        await rig.client.shutdown()
    }

    @Test func aNoteThatBecomesUnreadableDuringTheTurnIsReportedAsUnknown() async throws {
        let rig = try await ACPHarness.make(files: ["Plan.md": "one\n", "Other.md": "same\n"], excluded: [])
        let session = try await rig.openSession()
        // The comparison cannot open Plan.md (injected: a permission does not hide it from every user).
        await rig.client.setUnreadableNotesAtEnd(["Plan.md", "Fresh.md"])
        try await turn(rig, session) {
            try rig.env.write("Plan.md", "agent\n")
            try rig.env.write("Fresh.md", "new\n")
        }
        let changes = await rig.log.settledChanges().flatMap { $0 }
        for path in ["Plan.md", "Fresh.md"] {
            let change = changes.first { $0.path == path }
            #expect(change?.reason == .incompleteSnapshot, Comment(rawValue: path))
            #expect(change?.isRevertible == false, Comment(rawValue: path))
        }
        #expect(!changes.contains { $0.path == "Other.md" })
        await rig.client.shutdown()
    }

    @Test func aNoteReplacedByAFolderOrALinkIsNeverPassedOverInSilence() async throws {
        let rig = try await ACPHarness.make(
            files: ["Dir.md": "one\n", "Link.md": "two\n", "Target.md": "target\n"], excluded: [])
        let session = try await rig.openSession()
        try await turn(rig, session) {
            let fm = FileManager.default
            try fm.removeItem(at: rig.env.root.appendingPathComponent("Dir.md"))
            try fm.createDirectory(
                at: rig.env.root.appendingPathComponent("Dir.md"), withIntermediateDirectories: false)
            try fm.removeItem(at: rig.env.root.appendingPathComponent("Link.md"))
            try fm.createSymbolicLink(
                at: rig.env.root.appendingPathComponent("Link.md"),
                withDestinationURL: rig.env.root.appendingPathComponent("Target.md"))
        }
        let changes = await rig.log.settledChanges().flatMap { $0 }
        for path in ["Dir.md", "Link.md"] {
            #expect(changes.contains { $0.path == path }, Comment(rawValue: path))
        }
        // The way back never writes through the link or into the folder.
        for path in ["Dir.md", "Link.md"] where changes.first(where: { $0.path == path })?.isRevertible == true {
            var refused = false
            do { try await rig.client.revert(path: path) } catch { refused = true }
            #expect(refused, Comment(rawValue: path))
        }
        let target = try rig.env.read("Target.md")
        #expect(target == "target\n")
        await rig.client.shutdown()
    }

    @Test func aTurnCancelledWhileTheNotesAreReadSendsNoPrompt() async throws {
        let rig = try await ACPHarness.make(files: ["Plan.md": "one\n"], excluded: [])
        let session = try await rig.openSession()
        let client = rig.client
        await client.setAfterCaptureHook { await client.testMarkCancelling(session) }
        let reason = try await client.prompt(session: session, [.text("work")])
        #expect(reason == .cancelled)
        #expect(await rig.agent.requests("session/prompt").isEmpty)
        await client.shutdown()
    }

    @Test func aNoteLockedInPlaceAtTheStartIsNotCreatedWhenUnlocked() async throws {
        let rig = try await ACPHarness.make(
            files: ["Plan.md": "one\n", "Secret.md": "N62LOCK 1\nciphertext\n"], excluded: [])
        let session = try await rig.openSession()
        try await turn(rig, session) { try rig.env.write("Secret.md", "unlocked text\n") }
        let changes = await rig.log.settledChanges().flatMap { $0 }
        #expect(!changes.contains { $0.path == "Secret.md" })
        await rig.client.shutdown()
    }

    @Test func aRescanFindsTheSavesOfThePersonAmongTheRecentWrites() async throws {
        let rig = try await ACPHarness.make(files: ["Plan.md": "one\n", "Notes/A.md": "a\n"], excluded: [])
        await rig.client.testBeginSettling()
        try rig.env.vault.writeNote("typed\n", to: "Plan.md")
        await rig.client.vaultDidChange([.rescan])
        #expect(await rig.client.testEdited() == ["Plan.md"])
        try rig.env.vault.writeNote("typed a\n", to: "Notes/A.md")
        await rig.client.vaultDidChange([.subtreeChanged("Notes")])
        #expect(await rig.client.testEdited() == ["Plan.md", "Notes/A.md"])
        await rig.client.shutdown()
    }

    @Test func anApprovedWriteIsFoundUnderTheSpellingOfTheFileSystem() async throws {
        let rig = try await ACPHarness.make(files: ["Notes/Plan.md": "one\n"], excluded: [])
        await rig.client.testRemember("Notes/Plan.md", "approved\n")
        #expect(await rig.client.testAppliedText("Notes/Plan.md") == "approved\n")
        // Whether `notes/plan.md` is the same note depends on the volume; the file system decides, not the test.
        func number(_ path: String) -> Int? {
            let url = rig.env.root.appendingPathComponent(path)
            return (try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? Int
        }
        await rig.client.testRemember("notes/plan.md", "again\n")
        let sameNote = number("notes/plan.md") != nil && number("notes/plan.md") == number("Notes/Plan.md")
        #expect(await rig.client.testAppliedText("Notes/Plan.md") == (sameNote ? "again\n" : "approved\n"))
        #expect(await rig.client.testAppliedText("notes/plan.md") == "again\n")
        await rig.client.shutdown()
    }

    @Test func aSessionLeftInAnotherModeIsRestrictedAgainBeforeThePrompt() async throws {
        let modes: JSONValue = [
            "currentModeId": "default",
            "availableModes": [["id": "default", "name": "default"], ["id": "acceptEdits", "name": "edits"]],
        ]
        let answerSetMode: FakeAgent.Handler = { agent, method, rpc, _ in
            if method == "session/set_mode" { await agent.reply(rpc, [:]) }
        }
        let rig = try await ACPHarness.make(
            files: ["Plan.md": "one\n"], excluded: [], modes: modes, other: answerSetMode)
        let session = try await rig.openSession()
        _ = await rig.client.restrictMode(session: session, intent: .askBeforeChange)
        // The loop of modes was stopped with the agent in a mode that writes without asking.
        await rig.client.testSetMode(session, "acceptEdits")
        try await turn(rig, session) {}
        let sent = await rig.agent.requests("session/set_mode").compactMap { $0["params"]?["modeId"]?.stringValue }
        #expect(sent == ["default"])
        await rig.client.shutdown()
    }

    @Test func aSaveStaysTheEditorsAfterTheCacheOfOwnWritesForgot() async throws {
        let rig = try await ACPHarness.make(files: ["Plan.md": "one\n"], excluded: [])
        await rig.client.testBeginSettling()
        try rig.env.vault.writeNote("typed\n", to: "Plan.md")
        await rig.client.vaultDidChange([.changed("Plan.md")])
        #expect(await rig.client.testEdited() == ["Plan.md"])
        // Later the cache has forgotten the write (the turn is long) and the watcher reports the note again, with the
        // same content (a time stamp).
        rig.env.vault.ownWrites.forget("Plan.md")
        await rig.client.vaultDidChange([.changed("Plan.md")])
        #expect(await rig.client.testEdited() == ["Plan.md"])
        // Other content is not the save any more.
        try rig.env.write("Plan.md", "agent\n")
        await rig.client.vaultDidChange([.changed("Plan.md")])
        #expect(await rig.client.testEdited().isEmpty)
        await rig.client.shutdown()
    }

    @Test func aSecondSessionCannotPromptWhileATurnRuns() async throws {
        let answerLoad: FakeAgent.Handler = { agent, method, rpc, _ in
            if method == "session/load" { await agent.reply(rpc, .null) }
        }
        let rig = try await ACPHarness.make(
            files: ["Plan.md": "one\n"], excluded: [], loadSession: true, other: answerLoad)
        let first = try await rig.openSession()
        try await rig.client.loadSession("other-session")
        let running = Task { try await rig.client.prompt(session: first, [.text("work")]) }
        await eventually("prompt at the agent") { await rig.agent.requests("session/prompt").count == 1 }
        await #expect(throws: ACPError.promptInProgress) {
            try await rig.client.prompt(session: "other-session", [.text("more")])
        }
        let promptID = try #require(await rig.agent.requests("session/prompt").last?["id"])
        await rig.agent.reply(promptID, ["stopReason": "end_turn"])
        _ = try await running.value
        await rig.client.shutdown()
    }

    @Test func aRemoteAgentsTurnIsNotComparedWithTheLocalTree() async throws {
        // A remote agent writes on its server; what this device sees changing is the synchronization's (it is
        // followed by the panel's own window), so no snapshot is taken and no card with an undo is made.
        let rig = try await ACPHarness.make(files: ["Plan.md": "one\n"], excluded: [], isRemote: true)
        let session = try await rig.openSession()
        try await turn(rig, session) { try rig.env.write("Plan.md", "pulled from the server\n") }
        #expect(await rig.log.settledChanges().isEmpty)
        #expect(await rig.client.settledChanges.isEmpty)
        await rig.client.shutdown()
    }
}
