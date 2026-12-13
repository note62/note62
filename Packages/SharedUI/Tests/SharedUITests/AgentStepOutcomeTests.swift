import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// What a step says when the agent works outside the vault, why a call failed, and what a command shows (docs/08).
@Suite struct AgentStepOutcomeTests {
    private let visibility = AgentStepTests.visibility()

    private func describe(
        _ kind: AgentToolCard.Kind, title: String? = nil, paths: [String] = [], input: JSONValue? = nil
    ) -> AgentStep {
        AgentStepDescriber.describe(
            AgentStepCall(kind: kind, name: nil, title: title, paths: paths, input: input), visibility: visibility)
    }

    // MARK: Outside the vault

    @Test func aSearchOfAFileOutsideTheVaultDoesNotSayTheNotes() {
        let step = describe(.search, title: "Search for 'note62' in ~/agent/MEMORY.md", input: ["query": "note62"])
        #expect(step.targets.contains(.outsideVault))
        #expect(AgentStepText.title(step, state: .running) == "Searching for “note62” outside the vault")
        #expect(AgentStepText.title(step, state: .done) == "Searched for “note62” outside the vault")
        #expect(
            AgentStepText.title(step, state: .failed, failure: .notFound)
                == "Searching for “note62” outside the vault – not found")
    }

    @Test func aSearchWhosePathIsInTheLocationsIsOutsideToo() {
        let step = describe(.search, paths: ["/opt/agent/MEMORY.md"])
        #expect(AgentStepText.title(step, state: .running) == "Searching outside the vault")
        #expect(AgentStepText.title(step, state: .done) == "Searched outside the vault")
    }

    @Test func aSearchInTheVaultStillSaysTheNotes() {
        let step = describe(.search, title: "Search for 'x' in Garden.md", input: ["pattern": "x"])
        #expect(!step.targets.contains(.outsideVault))
        #expect(AgentStepText.title(step, state: .running) == "Searching for “x”")
        #expect(AgentStepText.title(describe(.search), state: .running) == "Searching the notes")
    }

    @Test func absolutePathsOfATitleAreFoundAfterQuotesAndPunctuation() {
        #expect(AgentStepDescriber.absolutePaths(in: "Search 'a' in `~/x/MEMORY.md`, then") == ["~/x/MEMORY.md"])
        #expect(AgentStepDescriber.absolutePaths(in: "Read Garden.md and/or Plan.md") == [])
        #expect(AgentStepDescriber.absolutePaths(in: nil) == [])
    }

    @Test func aCommandOutsideTheVaultShowsItselfButNeverItsResult() {
        let step = AgentStepDescriber.describe(command: "cat /etc/hosts", visibility: visibility)
        #expect(step.targets == [.outsideVault])
        #expect(step.showsInput)
        #expect(!step.showsOutput)
        let other = AgentStepDescriber.describe(command: "python3 --version /etc/passwd", visibility: visibility)
        #expect(other == AgentStep(.runCommand, [.program("python3")]))
        #expect(other.showsInput && !other.showsOutput)
        let home = AgentStepDescriber.describe(command: "cat ~/x.md", visibility: visibility)
        #expect(home.showsInput && !home.showsOutput)
    }

    @Test func aProtectedPathStillClosesTheCommand() {
        let step = AgentStepDescriber.describe(command: "cat Private/a.md /etc/hosts", visibility: visibility)
        #expect(!step.showsInput && !step.showsOutput)
    }

    // MARK: Why it failed

    @Test func theReasonOfAFailureIsTakenFromWhatTheToolSaid() {
        let plain = AgentStep(.searchNotes)
        #expect(AgentStepFailure.classify("The path is outside the vault.", step: plain) == .declinedByApp)
        #expect(AgentStepFailure.classify("This path is not available to the agent.", step: plain) == .declinedByApp)
        #expect(AgentStepFailure.classify("ENOENT: no such file or directory", step: plain) == .notFound)
        #expect(AgentStepFailure.classify("File not found: MEMORY.md", step: plain) == .notFound)
        #expect(AgentStepFailure.classify("Timed out", step: plain) == .toolError)
        #expect(AgentStepFailure.classify(nil, step: plain) == .toolError)
        // What the app does not let the agent see is declined, whatever the agent says about it.
        #expect(AgentStepFailure.classify("not found", step: AgentStep(.readNote, [.protected])) == .declinedByApp)
        // An outside path alone says nothing about why.
        #expect(AgentStepFailure.classify(nil, step: AgentStep(.searchNotes, [.outsideVault])) == .toolError)
    }

    @Test func theMessageComesFromTheContentAndFromTheRawOutput() {
        #expect(AgentStepFailure.message(content: [.text("No such file")], rawOutput: nil) == "No such file")
        #expect(AgentStepFailure.message(content: nil, rawOutput: ["error": "denied"]) == "denied")
        #expect(AgentStepFailure.message(content: nil, rawOutput: "plain") == "plain")
        #expect(AgentStepFailure.message(content: [.terminal(id: "t")], rawOutput: nil) == nil)
    }

    @Test func theTitleOfAFailedStepGivesTheReason() {
        let step = AgentStep(.readNote, [.note("Plan")])
        #expect(AgentStepText.title(step, state: .failed) == "Reading note “Plan” – failed")
        #expect(
            AgentStepText.title(step, state: .failed, failure: .declinedByApp)
                == "Reading note “Plan” – declined by the app")
        #expect(
            AgentStepText.title(step, state: .failed, failure: .toolError)
                == "Reading note “Plan” – error of the agent's tool")
        // A call that did not fail says nothing about a reason.
        #expect(AgentStepText.title(step, state: .done, failure: .notFound) == "Read note “Plan”")
    }

    // MARK: A command

    @Test func theExitCodeIsReadFromTheRawOutput() {
        #expect(AgentStepFailure.exitCode(of: ["exit_code": 1]) == 1)
        #expect(AgentStepFailure.exitCode(of: ["exitCode": "0"]) == 0)
        #expect(AgentStepFailure.exitCode(of: ["metadata": ["exit_code": 2]]) == 2)
        #expect(AgentStepFailure.exitCode(of: ["stdout": "x"]) == nil)
        #expect(AgentStepFailure.exitCode(of: nil) == nil)
    }

    @MainActor @Test func aCommandWithoutArgumentsShowsTheTitleTheAgentSent() {
        let step = describe(.execute, title: "Run git status")
        #expect(step.action == .runCommand)
        #expect(step.showsInput && !step.showsOutput)
        let card = AgentToolCard(
            id: "t", title: "Run git status", kind: .execute, status: .completed, detail: nil, paths: [])
        #expect(AgentPanelModel.inputDetail(of: card, root: AgentStepTests.root) == "Run git status")
    }

    @Test func aCommandRecognisedAsAReadOrAListingStillShowsTheExitCode() {
        let step = AgentStepDescriber.describe(command: "ls /nonexistent", visibility: visibility)
        #expect(step.action != .runCommand)
        var card = AgentToolCard(
            id: "t", title: "ls /nonexistent", kind: .execute, status: .failed, detail: "listing", paths: [])
        card.step = step
        card.exitCode = 2
        let item = AgentSteps.stepItem(AgentChatEntry(id: 1, kind: .toolCall(card)))
        #expect(item?.output == "Exit code 2")
        // A call that is not a command never shows a code.
        card.kind = .read
        #expect(AgentSteps.stepItem(AgentChatEntry(id: 1, kind: .toolCall(card)))?.output == nil)
    }

    @MainActor @Test func aCommandWithArgumentsShowsTheCommand() {
        let card = AgentToolCard(
            id: "t", title: "x", kind: .execute, status: .completed, detail: nil, paths: [],
            rawInput: ["command": ["bash", "-lc", "git log --oneline"]])
        #expect(AgentPanelModel.inputDetail(of: card, root: AgentStepTests.root) == "git log --oneline")
    }

    @Test func theLineOfACommandShowsTheExitCodeAndNeverItsOutput() {
        var step = AgentStep(.runCommand, [.program("git")])
        step.showsInput = true
        var card = AgentToolCard(
            id: "t", title: "git status", kind: .execute, status: .completed, detail: "secret output", paths: [])
        card.step = step
        card.input = "git status"
        card.exitCode = 1
        let item = AgentSteps.stepItem(AgentChatEntry(id: 1, kind: .toolCall(card)))
        #expect(item?.input == "git status")
        #expect(item?.output == "Exit code 1")
        card.exitCode = nil
        #expect(AgentSteps.stepItem(AgentChatEntry(id: 1, kind: .toolCall(card)))?.output == nil)
    }

    @Test func aSearchedTextThatLooksLikeAPathIsNotAPlace() {
        let step = describe(
            .search, title: "Search for '/api/login' in Garden.md", paths: ["Garden.md"],
            input: ["query": "/api/login", "path": "Garden.md"])
        #expect(!step.targets.contains(.outsideVault))
        let onlyTitle = describe(.search, title: "Search for '/api/login'")
        #expect(!onlyTitle.targets.contains(.outsideVault))
        let outside = describe(.search, title: "Search for 'x' in /etc/hosts", input: ["query": "x"])
        #expect(outside.targets.contains(.outsideVault))
    }
}

/// The same through the panel with a scripted agent (no real agent is started).
extension AgentPanelACPTests {
    private func outcomeRows(_ panel: AgentPanelModel) -> [AgentStepRow] {
        AgentSteps.lines(panel.entries).compactMap { if case .steps(let row) = $0 { row } else { nil } }
    }

    @Test func aFailedSearchOutsideTheVaultSaysSoAndWhy() async throws {
        let setup = try await setup([
            [
                .toolCall(
                    id: "t1", title: "Search for 'note62' in ~/agent/MEMORY.md", kind: "search", status: "in_progress"),
                .toolUpdate(id: "t1", status: "failed", text: "ENOENT: no such file or directory"),
                .text("Done."),
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Look"))
        let line = try #require(outcomeRows(setup.panel).first)
        #expect(line.state == .failed)
        #expect(line.title == "Searching outside the vault – not found")
        #expect(line.items[0].failure == .notFound)
    }

    private func toolCard(_ panel: AgentPanelModel) -> AgentToolCard? {
        for entry in panel.entries { if case .toolCall(let card) = entry.kind { return card } }
        return nil
    }

    @Test func aFailureReportedWhileInProgressIsKeptWhenTheCallFailsWithNothingElse() async throws {
        let setup = try await setup([
            [
                .toolCall(
                    id: "t1", title: "Search for 'note62' in ~/agent/MEMORY.md", kind: "search", status: "in_progress"),
                .toolUpdate(id: "t1", status: "in_progress", text: "ENOENT: no such file or directory"),
                .toolUpdate(id: "t1", status: "failed", text: nil),
                .text("Done."),
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Look"))
        let line = try #require(outcomeRows(setup.panel).first)
        #expect(line.state == .failed)
        #expect(line.items[0].failure == .notFound)
        #expect(line.title == "Searching outside the vault – not found")
    }

    @Test func theErrorInRawOutputSentEarlierIsKeptAndTheExitCodeToo() async throws {
        let setup = try await setup([
            [
                .toolCall(id: "t1", title: "Run ls", kind: "execute", status: "in_progress"),
                .toolUpdate(
                    id: "t1", status: "in_progress", text: nil,
                    rawOutput: ["error": "outside the workspace", "exit_code": 2]),
                .toolUpdate(id: "t1", status: "failed", text: nil),
                .text("Done."),
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Run"))
        let card = try #require(toolCard(setup.panel))
        #expect(card.status == .failed)
        #expect(card.failure == .declinedByApp)
        #expect(card.exitCode == 2)
    }

    @Test func aLaterGenericErrorDoesNotReplaceAnEarlierPreciseOne() async throws {
        let setup = try await setup([
            [
                .toolCall(id: "t1", title: "Read Plan.md", kind: "read", status: "in_progress"),
                .toolUpdate(id: "t1", status: "in_progress", text: "file not found"),
                .toolUpdate(id: "t1", status: "failed", text: "Something went wrong"),
                .text("Done."),
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Read"))
        #expect(try #require(toolCard(setup.panel)).failure == .notFound)
    }

    @Test func aFailedCallWithoutAnyMessageIsAToolErrorAndACompletedOneHasNoFailure() async throws {
        let setup = try await setup([
            [
                .toolCall(id: "t1", title: "Read Plan.md", kind: "read", status: "in_progress"),
                .toolUpdate(id: "t1", status: "failed", text: nil),
                .toolCall(id: "t2", title: "Read Garden.md", kind: "read", status: "in_progress"),
                .toolUpdate(id: "t2", status: "in_progress", text: "not found"),
                .toolUpdate(id: "t2", status: "completed", text: nil),
                .text("Done."),
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Read"))
        let cards = setup.panel.entries.compactMap { entry -> AgentToolCard? in
            if case .toolCall(let card) = entry.kind { card } else { nil }
        }
        #expect(cards.map(\.failure) == [.toolError, nil])
    }

    @Test func aCommandTheAgentSentNoArgumentsForShowsWhatItSent() async throws {
        let setup = try await setup([
            [
                .toolCall(id: "t1", title: "Run git status", kind: "execute", status: "in_progress"),
                .toolUpdate(id: "t1", status: "completed", text: "On branch main"),
                .text("Done."),
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Status"))
        let item = try #require(outcomeRows(setup.panel).first?.items.first)
        #expect(item.title == "Ran a command")
        #expect(item.input == "Run git status")
        // The output of a command is never shown.
        #expect(item.output == nil)
    }

    @Test func aCommandOutsideTheVaultShowsTheCommandInTheDetail() async throws {
        let setup = try await setup([
            [
                .toolCall(
                    id: "t1", title: "cat /etc/hosts", kind: "execute", status: "completed",
                    rawInput: ["command": "cat /etc/hosts"]),
                .text("Done."),
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Hosts"))
        let item = try #require(outcomeRows(setup.panel).first?.items.first)
        #expect(item.title == "Read a file outside the vault")
        #expect(item.input == "cat /etc/hosts")
        #expect(item.output == nil)
    }
}
