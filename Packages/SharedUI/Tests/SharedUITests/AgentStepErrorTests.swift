import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The command and the reason of the error of a failed call (docs/08, #635): what is shown, what is left out and what
/// the line says when the agent sent nothing.
@Suite struct AgentStepErrorTests {
    private let visibility = AgentStepTests.visibility()

    // MARK: The text of the error

    @Test func theTextComesFromTheErrorFieldsAndFromTheContentOnlyWhenTheResultMayBeShown() {
        let fenced: [ACPToolContent] = [.text("```console\nsh: x: not found\n```\n~~~\n")]
        #expect(AgentStepFailure.errorText(content: fenced, rawOutput: nil, includesResult: true) == "sh: x: not found")
        let long: [ACPToolContent] = [.text("````c++\nboom\n````")]
        #expect(AgentStepFailure.errorText(content: long, rawOutput: nil, includesResult: true) == "boom")
        // What a command printed is in the content: it is not the text of the error.
        #expect(AgentStepFailure.errorText(content: fenced, rawOutput: nil, includesResult: false) == nil)
        #expect(AgentStepFailure.errorText(content: nil, rawOutput: "printed", includesResult: false) == nil)
        let fields: JSONValue = ["error": "denied", "stderr": "no"]
        #expect(AgentStepFailure.errorText(content: nil, rawOutput: fields, includesResult: false) == "denied no")
        let printed: JSONValue = ["stdout": "a note", "output": "b", "exit_code": 1]
        #expect(AgentStepFailure.errorText(content: nil, rawOutput: printed, includesResult: true) == nil)
        #expect(AgentStepFailure.errorText(content: [.terminal(id: "t")], rawOutput: nil, includesResult: true) == nil)
        #expect(AgentStepFailure.errorText(content: [.text("  \n\n")], rawOutput: nil, includesResult: true) == nil)
    }

    @Test func aWordWithoutASlashOrAnExtensionThatIsASymbolicLinkToAHiddenThingIsNotSafe() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("n62-err-\(UUID().uuidString)")
        let root = base.appendingPathComponent("Vault")
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("Excluded"), withIntermediateDirectories: true)
        try "x".write(to: root.appendingPathComponent("Locked.md.n62lock"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("alias"),
            withDestinationURL: root.appendingPathComponent("Locked.md.n62lock"))
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("folderlink"), withDestinationURL: root.appendingPathComponent("Excluded"))
        defer { try? FileManager.default.removeItem(at: base) }
        let visibility = AgentStepVisibility(root: root) { VaultPath.folded($0).hasPrefix("excluded") }
        #expect(!AgentStepDescriber.isSafeErrorText("cannot read alias: denied", visibility: visibility))
        #expect(!AgentStepDescriber.isSafeErrorText("cannot read folderlink: denied", visibility: visibility))
        #expect(AgentStepDescriber.isSafeErrorText("cannot read plain: denied", visibility: visibility))
        // The same word with the marks around it that a text puts there.
        for spelling in [
            "./alias", "../Vault/alias", "\"alias\"", "(alias)", "alias,", "'./folderlink'", "(../Vault/folderlink),",
        ] {
            #expect(
                !AgentStepDescriber.isSafeErrorText("failed at \(spelling) now", visibility: visibility), "\(spelling)")
        }
        for spelling in ["./plain", "../Vault/plain", "\"plain\"", "(plain)", "plain,", ".hidden"] {
            #expect(
                AgentStepDescriber.isSafeErrorText("failed at \(spelling) now", visibility: visibility), "\(spelling)")
        }
        // A text with more different words than a message of this size has is not trusted.
        let many = (0..<700).map { "w\($0)" }.joined(separator: " ")
        #expect(!AgentStepDescriber.isSafeErrorText(many, visibility: visibility))
    }

    @Test func aTextThatNamesWhatTheAgentMayNotSeeIsNotSafe() {
        #expect(AgentStepDescriber.isSafeErrorText("cat: Garden.md: No such file or directory", visibility: visibility))
        #expect(!AgentStepDescriber.isSafeErrorText("cat: Private/a.md: Permission denied", visibility: visibility))
        // Another spelling of the same name.
        #expect(!AgentStepDescriber.isSafeErrorText("cannot open 'PRIVATE/a.md'", visibility: visibility))
        #expect(!AgentStepDescriber.isSafeErrorText("line 3 of /x/secret/Diary/day.md", visibility: visibility))
        #expect(!AgentStepDescriber.isSafeErrorText("bad .note62/index.sqlite", visibility: visibility))
        #expect(!AgentStepDescriber.isSafeErrorText(String(repeating: "x ", count: 3000), visibility: visibility))
    }

    // MARK: The command from a later update

    @Test func aLaterUpdateWithOtherFieldsDoesNotTakeBackTheCommand() {
        let first: JSONValue = ["command": "git status"]
        let later: JSONValue = ["description": "Show the state"]
        let merged = AgentStepDescriber.merged(first, with: later)
        #expect(AgentStepDescriber.commandString(merged) == "git status")
        #expect(AgentStepDescriber.merged(first, with: [:]) == first)
        #expect(AgentStepDescriber.commandString(AgentStepDescriber.merged(nil, with: first)) == "git status")
        // The newer value of a field wins.
        #expect(
            AgentStepDescriber.commandString(AgentStepDescriber.merged(first, with: ["command": "git log"]))
                == "git log")
    }

    @Test func theSentenceOfTheDescriptionDoesNotCloseTheCommand() {
        let input: JSONValue = ["command": "git status", "description": "Show (and count) the changed notes?"]
        #expect(AgentStepDescriber.isSafeInput(input, visibility: visibility))
        let step = AgentStepDescriber.describe(
            AgentStepCall(kind: .execute, name: nil, title: "Terminal", paths: [], input: input), visibility: visibility
        )
        #expect(step.showsInput)
        // A description that names a protected note still closes it.
        let named: JSONValue = ["command": "git status", "description": "Open Private/a.md"]
        #expect(!AgentStepDescriber.isSafeInput(named, visibility: visibility))
        // A command with an expansion stays closed, as before.
        #expect(!AgentStepDescriber.describe(command: "ls *.md", visibility: visibility).showsInput)
    }

    @MainActor @Test func aCallOfKindOtherThatSendsACommandIsRunningIt() {
        let step = AgentStepDescriber.describe(
            AgentStepCall(kind: .other, name: nil, title: "Bash", paths: [], input: ["command": "git status"]),
            visibility: visibility)
        #expect(step.action == .runCommand)
        #expect(step.showsInput)
        let card = AgentToolCard(
            id: "t", title: "Bash", kind: .other, status: .failed, detail: nil, paths: [],
            rawInput: ["command": "git status"])
        #expect(AgentPanelModel.inputDetail(of: card, root: AgentStepTests.root) == "git status")
    }

    // MARK: The line

    private func item(_ configure: (inout AgentToolCard) -> Void) -> AgentStepItem? {
        var step = AgentStep(.runCommand, [.program("git")])
        step.showsInput = true
        var card = AgentToolCard(id: "t", title: "Terminal", kind: .execute, status: .failed, detail: nil, paths: [])
        card.step = step
        configure(&card)
        return AgentSteps.stepItem(AgentChatEntry(id: 1, kind: .toolCall(card)))
    }

    @Test func theLineOfAFailedCallShowsTheTextOfTheError() throws {
        let line = try #require(
            item {
                $0.errorText = "fatal: not a git repository"; $0.input = "git status"
            })
        #expect(line.errorText == "fatal: not a git repository")
        #expect(line.note == nil)
        #expect(line.input == "git status")
        #expect(AgentStepRow(id: 1, items: [line]).hasDetail)
    }

    @Test func aFailedCallWithNothingFromTheAgentSaysSo() throws {
        let bare = try #require(item { _ in })
        #expect(bare.note == .nothingSent)
        #expect(bare.noteText == "The agent sent neither the command nor the reason for the error.")
        let withCommand = try #require(
            item {
                $0.input = "git status"; $0.sentCommand = true
            })
        #expect(withCommand.noteText == "The agent did not say why the call failed.")
        #expect(AgentStepRow(id: 1, items: [bare]).hasDetail)
    }

    @Test func aCallThatTouchesWhatIsHiddenSaysThatTheDetailIsHidden() throws {
        let withheld = try #require(item { $0.errorWithheld = true })
        #expect(withheld.note == .hidden)
        #expect(withheld.errorText == nil)
        #expect(withheld.noteText == "The details are hidden: they could hold what the agent may not see.")
        var step = AgentStep(.readNote, [.protected])
        step.showsInput = false
        let closed = try #require(
            item {
                $0.step = step; $0.errorText = "text that must not be shown"
            })
        #expect(closed.errorText == nil)
        #expect(closed.note == .hidden)
    }

    @Test func aCallThatDidNotFailShowsNoTextAndNoNote() throws {
        let done = try #require(
            item {
                $0.status = .completed; $0.errorText = "old"
            })
        #expect(done.errorText == nil && done.note == nil)
    }

    // MARK: The history

    private func roundTrip(_ card: AgentToolCard) throws -> AgentToolCard {
        let data = try JSONEncoder().encode(StoredEntry(AgentChatEntry(id: 1, kind: .toolCall(card))))
        let back = try JSONDecoder().decode(StoredEntry.self, from: data)
        guard case .toolCall(let restored) = AgentChatEntry.Kind.restored(back).kind else {
            Issue.record("expected a tool call")
            return card
        }
        return restored
    }

    @Test func theTextOfTheErrorComesBackWithTheCardOnlyWhenTheCallIsOpen() throws {
        var step = AgentStep(.runCommand, [.program("git")])
        step.showsInput = true
        var card = AgentToolCard(id: "t", title: "", kind: .execute, status: .failed, detail: nil, paths: [])
        card.step = step
        card.errorText = "fatal: not a git repository"
        #expect(try roundTrip(card).errorText == "fatal: not a git repository")
        card.step?.showsInput = false
        let closed = try roundTrip(card)
        #expect(closed.errorText == nil)
        // A call that did not fail keeps no text.
        card.step?.showsInput = true
        card.status = .completed
        #expect(try roundTrip(card).errorText == nil)
    }

    @Test func aRecordFromBeforeTheTextOfTheErrorDoesNotClaimThatTheAgentSentNothing() throws {
        let json = """
            {"toolCall":{"_0":{"id":"t","kind":"execute","status":"failed","paths":[],
            "step":{"action":"runCommand","targets":[],"showsInput":true,"showsOutput":false}}}}
            """
        let stored = try JSONDecoder().decode(StoredEntry.self, from: Data(json.utf8))
        guard case .toolCall(let card) = AgentChatEntry.Kind.restored(stored).kind else {
            Issue.record("expected a tool call")
            return
        }
        #expect(!card.isErrorRecorded)
        #expect(AgentSteps.stepItem(AgentChatEntry(id: 1, kind: .toolCall(card)))?.note != .nothingSent)
    }
}

/// The same through the panel with a scripted agent (no real agent is started).
extension AgentPanelACPTests {
    private func errorCard(_ panel: AgentPanelModel) -> AgentToolCard? {
        for entry in panel.entries { if case .toolCall(let card) = entry.kind { return card } }
        return nil
    }

    @Test func theCommandFromALaterUpdateAndTheTextOfTheErrorAreShown() async throws {
        let setup = try await setup([
            [
                .toolCall(id: "t1", title: "Terminal", kind: "execute", status: "pending", rawInput: [:]),
                .toolUpdate(
                    id: "t1", status: "in_progress", text: nil,
                    rawInput: ["command": "git status", "description": "Show it?"]),
                // An update with other fields keeps the command.
                .toolUpdate(id: "t1", status: "in_progress", text: nil, rawInput: ["description": "Show it?"]),
                .toolUpdate(
                    id: "t1", status: "failed", text: "printed output",
                    rawOutput: ["error": "fatal: not a git repository"]),
                .text("Done."),
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Status"))
        let card = try #require(errorCard(setup.panel))
        #expect(card.status == .failed)
        #expect(card.input == "git status")
        #expect(card.errorText == "fatal: not a git repository")
        let item = try #require(AgentSteps.stepItem(AgentChatEntry(id: 1, kind: .toolCall(card))))
        #expect(item.errorText == "fatal: not a git repository")
        #expect(item.note == nil)
    }

    @Test func theTextOfTheErrorSentEarlierIsKeptWhenTheCallFailsWithNothingElse() async throws {
        let setup = try await setup([
            [
                .toolCall(
                    id: "t1", title: "Run ls", kind: "execute", status: "in_progress", rawInput: ["command": "ls"]),
                .toolUpdate(
                    id: "t1", status: "in_progress", text: nil,
                    rawOutput: ["error": "ls: x: No such file", "exit_code": 1]),
                .toolUpdate(id: "t1", status: "failed", text: nil),
                .text("Done."),
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Run"))
        let card = try #require(errorCard(setup.panel))
        #expect(card.errorText == "ls: x: No such file")
        #expect(card.exitCode == 1)
    }

    @Test func aFailedCallThatSentNothingSaysSo() async throws {
        let setup = try await setup([
            [
                .toolCall(id: "t1", title: "Terminal", kind: "execute", status: "in_progress"),
                .toolUpdate(id: "t1", status: "failed", text: nil),
                .text("Done."),
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Run"))
        let card = try #require(errorCard(setup.panel))
        let item = try #require(AgentSteps.stepItem(AgentChatEntry(id: 1, kind: .toolCall(card))))
        #expect(item.errorText == nil)
        #expect(item.note == .nothingSent || item.note == .hidden)
    }

    @Test func anErrorThatNamesAnExcludedFolderIsLeftOut() async throws {
        let setup = try await setup([
            [
                .toolCall(
                    id: "t1", title: "Terminal", kind: "execute", status: "in_progress",
                    rawInput: ["command": "python3 check.py"]),
                .toolUpdate(
                    id: "t1", status: "failed", text: nil, rawOutput: ["stderr": "KeyError reading Personal/Diary.md"]),
                .text("Done."),
            ]
        ])
        defer { finish(setup) }
        setup.settings.addExcludedFolder("Personal")
        #expect(await ask(setup, "Run"))
        let card = try #require(errorCard(setup.panel))
        #expect(card.errorText == nil)
        #expect(card.errorWithheld)
        let item = try #require(AgentSteps.stepItem(AgentChatEntry(id: 1, kind: .toolCall(card))))
        #expect(item.note == .hidden)
        // The command itself is still open: it names nothing protected.
        #expect(item.input == "python3 check.py")
    }

    @Test func aFailedCommandInAnExcludedFolderShowsNeitherTheCommandNorTheError() async throws {
        let setup = try await setup([
            [
                .toolCall(
                    id: "t1", title: "cat Personal/Diary.md", kind: "execute", status: "in_progress",
                    rawInput: ["command": "cat Personal/Diary.md"]),
                .toolUpdate(id: "t1", status: "failed", text: "Dear diary, the text of the note"),
                .text("Done."),
            ]
        ])
        defer { finish(setup) }
        setup.settings.addExcludedFolder("Personal")
        #expect(await ask(setup, "Read"))
        let card = try #require(errorCard(setup.panel))
        #expect(card.input == nil)
        #expect(card.errorText == nil)
        let item = try #require(AgentSteps.stepItem(AgentChatEntry(id: 1, kind: .toolCall(card))))
        #expect(item.input == nil && item.errorText == nil)
        #expect(item.note == .hidden)
    }

    @Test func whatACommandPrintedIsNeverTheTextOfTheError() async throws {
        let setup = try await setup([
            [
                .toolCall(
                    id: "t1", title: "Terminal", kind: "execute", status: "in_progress",
                    rawInput: ["command": "grep -rh heslo ."]),
                .toolUpdate(id: "t1", status: "failed", text: "```console\nheslo: tajne z Personal/Diary.md\n```"),
                .toolCall(
                    id: "t2", title: "Terminal", kind: "execute", status: "in_progress",
                    rawInput: ["command": "python3 skript.py"]),
                .toolUpdate(id: "t2", status: "failed", text: "Traceback ... heslo = 'tajne'", rawOutput: "tajne"),
                .text("Done."),
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Run"))
        let cards = setup.panel.entries.compactMap { entry -> AgentToolCard? in
            if case .toolCall(let card) = entry.kind { card } else { nil }
        }
        try #require(cards.count == 2)
        for card in cards {
            #expect(card.errorText == nil)
            let item = try #require(AgentSteps.stepItem(AgentChatEntry(id: 1, kind: .toolCall(card))))
            #expect(item.errorText == nil)
            #expect(item.note != nil)
            // Nor does it get into the history.
            let stored = try #require(StoredEntry(AgentChatEntry(id: 1, kind: .toolCall(card))))
            guard case .toolCall(let call) = stored else { continue }
            #expect(call.errorText == nil)
        }
    }

    @Test func aTextFromTheResultOfAReadIsNotKeptWhenTheCallTurnsIntoACommand() async throws {
        let setup = try await setup([
            [
                .toolCall(
                    id: "t1", title: "Read Garden.md", kind: "read", status: "in_progress",
                    rawInput: ["file_path": "Garden.md"]),
                .toolUpdate(id: "t1", status: "in_progress", text: "heslo: tajne"),
                .update([
                    "sessionUpdate": "tool_call_update", "toolCallId": "t1", "kind": "execute", "status": "failed",
                    "rawInput": ["command": "grep -rh heslo ."],
                ]),
                .text("Done."),
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Run"))
        let card = try #require(errorCard(setup.panel))
        #expect(card.status == .failed)
        #expect(card.errorText == nil)
        let stored = try #require(StoredEntry(AgentChatEntry(id: 1, kind: .toolCall(card))))
        guard case .toolCall(let call) = stored else { return }
        #expect(call.errorText == nil)
    }

    @Test func aRestoredConversationShowsTheSameDetailAsTheLiveOne() async throws {
        let setup = try await setup([
            [
                .toolCall(
                    id: "t1", title: "ls Garden", kind: "other", status: "in_progress",
                    rawInput: ["command": "ls Garden"]),
                .toolUpdate(
                    id: "t1", status: "failed", text: nil, rawOutput: ["stderr": "ls: no access", "exit_code": 2]),
                .toolCall(id: "t2", title: "Terminal", kind: "other", status: "in_progress"),
                .toolUpdate(id: "t2", status: "failed", text: nil),
                .text("Done."),
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Run"))
        let cards = setup.panel.entries.compactMap { entry -> AgentToolCard? in
            if case .toolCall(let card) = entry.kind { card } else { nil }
        }
        try #require(cards.count == 2)
        for card in cards {
            let live = try #require(AgentSteps.stepItem(AgentChatEntry(id: 1, kind: .toolCall(card))))
            let data = try JSONEncoder().encode(StoredEntry(AgentChatEntry(id: 1, kind: .toolCall(card))))
            let back = try JSONDecoder().decode(StoredEntry.self, from: data)
            guard case .toolCall(let restoredCard) = AgentChatEntry.Kind.restored(back).kind else {
                Issue.record("expected a tool call")
                return
            }
            let restored = try #require(AgentSteps.stepItem(AgentChatEntry(id: 1, kind: .toolCall(restoredCard))))
            #expect(restored.input == live.input)
            #expect(restored.output == live.output)
            #expect(restored.errorText == live.errorText)
            #expect(restored.note == live.note)
            #expect(restored.noteText == live.noteText)
        }
        let first = try #require(AgentSteps.stepItem(AgentChatEntry(id: 1, kind: .toolCall(cards[0]))))
        #expect(first.output == "Exit code 2")
    }

    @Test func aProtectedPathBeyondTheLimitsOfTheCheckIsNeverShown() async throws {
        for length in [2500, 5000] {
            let setup = try await setup([
                [
                    .toolCall(
                        id: "t1", title: "Terminal", kind: "execute", status: "in_progress",
                        rawInput: ["command": "python3 check.py"]),
                    .toolUpdate(
                        id: "t1", status: "failed", text: nil,
                        rawOutput: ["stderr": .string(String(repeating: "x", count: length) + " Personal/Diary.md")]),
                    .text("Done."),
                ]
            ])
            defer { finish(setup) }
            setup.settings.addExcludedFolder("Personal")
            #expect(await ask(setup, "Run"))
            let card = try #require(errorCard(setup.panel))
            #expect(card.errorText == nil, "length \(length)")
            #expect(card.errorWithheld)
        }
    }

    @Test func aCommandThatTheAgentDidNotSendIsToldEvenWhenTheLineShowsItsTitle() async throws {
        let setup = try await setup([
            [
                .toolCall(id: "t1", title: "Terminal", kind: "execute", status: "in_progress"),
                .toolUpdate(id: "t1", status: "failed", text: nil),
                .toolCall(
                    id: "t2", title: "Terminal", kind: "execute", status: "in_progress",
                    rawInput: ["command": "git status"]),
                .toolUpdate(id: "t2", status: "failed", text: nil),
                .text("Done."),
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Run"))
        let items = setup.panel.entries.compactMap { entry -> AgentStepItem? in
            if case .toolCall = entry.kind { AgentSteps.stepItem(entry) } else { nil }
        }
        try #require(items.count == 2)
        #expect(items[0].input == "Terminal")
        #expect(items[0].noteText == "The agent sent neither the command nor the reason for the error.")
        #expect(items[1].noteText == "The agent did not say why the call failed.")
    }

    @Test func aStructuredErrorOfAReadSurvivesTheCallTurningIntoACommand() async throws {
        let setup = try await setup([
            [
                .toolCall(
                    id: "t1", title: "Read Garden.md", kind: "read", status: "in_progress",
                    rawInput: ["file_path": "Garden.md"]),
                .toolUpdate(id: "t1", status: "in_progress", text: nil, rawOutput: ["error": "No such file"]),
                .update([
                    "sessionUpdate": "tool_call_update", "toolCallId": "t1", "kind": "execute", "status": "failed",
                    "rawInput": ["command": "ls Garden.md"],
                ]),
                .text("Done."),
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Run"))
        let card = try #require(errorCard(setup.panel))
        #expect(card.errorText == "No such file")
    }

    @Test func theFenceWithASpaceBeforeTheLanguageIsDropped() {
        let content: [ACPToolContent] = [.text("``` python\nboom\n```")]
        let result = AgentStepFailure.errorTexts(content: content, rawOutput: nil, includesResult: true)
        #expect(result.text == "boom" && result.usesResult)
        let structured = AgentStepFailure.errorTexts(content: content, rawOutput: ["error": "e"], includesResult: false)
        #expect(structured.text == "e" && !structured.usesResult)
    }

    @Test func aProtectedPathAfterTheCutOfTheTextIsStillFound() async throws {
        let long = String(repeating: "x", count: 320)
        let setup = try await setup([
            [
                .toolCall(
                    id: "t1", title: "Terminal", kind: "execute", status: "in_progress",
                    rawInput: ["command": "python3 check.py"]),
                .toolUpdate(
                    id: "t1", status: "failed", text: nil, rawOutput: ["stderr": .string(long + " Personal/Diary.md")]),
                .text("Done."),
            ]
        ])
        defer { finish(setup) }
        setup.settings.addExcludedFolder("Personal")
        #expect(await ask(setup, "Run"))
        let card = try #require(errorCard(setup.panel))
        #expect(card.errorText == nil)
        #expect(card.errorWithheld)
    }

    @Test func theExitCodeOfACommandOfKindOtherIsShown() async throws {
        let setup = try await setup([
            [
                .toolCall(
                    id: "t1", title: "Bash", kind: "other", status: "in_progress", rawInput: ["command": "python3 x.py"]
                ),
                .toolUpdate(id: "t1", status: "failed", text: nil, rawOutput: ["exit_code": 3]),
                .text("Done."),
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Run"))
        let card = try #require(errorCard(setup.panel))
        let item = try #require(AgentSteps.stepItem(AgentChatEntry(id: 1, kind: .toolCall(card))))
        #expect(item.output == "Exit code 3")
    }
}
