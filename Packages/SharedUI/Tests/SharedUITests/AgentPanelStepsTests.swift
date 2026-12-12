import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The lines of the steps of an ACP agent in the panel (docs/08): the description, the detail and the privacy.
extension AgentPanelACPTests {
    private func rows(_ panel: AgentPanelModel) -> [AgentStepRow] {
        AgentSteps.lines(panel.entries).compactMap { if case .steps(let row) = $0 { row } else { nil } }
    }

    @Test func aShellReadIsALineAndKeepsTheCommandAsDetail() async throws {
        let setup = try await setup([
            [
                .toolCall(
                    id: "t1", title: "cat Garden.md", kind: "execute", status: "in_progress",
                    rawInput: ["command": "cat Garden.md"]),
                .toolUpdate(id: "t1", status: "completed", text: "# Garden"),
                .toolCall(
                    id: "t2", title: "cat Garden.md", kind: "execute", status: "completed",
                    rawInput: ["command": "cat Garden.md"]),
                .text("Done."),
            ]
        ])
        defer { finish(setup) }
        #expect(await ask(setup, "Read it"))
        let lines = rows(setup.panel)
        try #require(lines.count == 1, "\(lines)")
        #expect(lines[0].title == "Read 2 notes")
        #expect(lines[0].items[0].step == AgentStep(.readNote, [.note("Garden")]))
        #expect(lines[0].items[0].input == "cat Garden.md")
        #expect(lines[0].items[0].output == "# Garden")
    }

    @Test func aStepInAnExcludedFolderIsNotNamedAndKeepsNoDetail() async throws {
        let setup = try await setup([
            [
                .toolCall(
                    id: "t1", title: "cat Personal/Diary.md", kind: "execute", status: "in_progress",
                    rawInput: ["command": "cat Personal/Diary.md"]),
                .toolUpdate(id: "t1", status: "completed", text: "Dear diary, the text of the note"),
            ]
        ])
        defer { finish(setup) }
        setup.settings.addExcludedFolder("Personal")
        #expect(await ask(setup, "Read it"))
        let item = try #require(rows(setup.panel).first?.items.first)
        #expect(item.step == AgentStep(.readNote, [.protected]))
        #expect(item.input == nil)
        #expect(item.output == nil)
        #expect(item.title == "Read a protected item")
    }

    @Test func aStepThatDidNotFinishWhenTheTurnIsCancelledIsInterrupted() async throws {
        let setup = try await setup([
            [
                .toolCall(
                    id: "t1", title: "cat Garden.md", kind: "execute", status: "in_progress",
                    rawInput: ["command": "cat Garden.md"]),
                .hang,
            ]
        ])
        defer { finish(setup) }
        _ = await ask(setup, "Read it", wait: false)
        #expect(await eventually { !self.rows(setup.panel).isEmpty })
        #expect(rows(setup.panel).first?.state == .running)
        setup.panel.cancel()
        #expect(await eventually { !setup.panel.isRunning })
        let line = try #require(rows(setup.panel).first)
        #expect(line.state == .interrupted)
        #expect(line.title == "Reading note “Garden” – interrupted")
    }

    @Test func theDetailOfAReadInAnExcludedFolderIsNotKeptEvenWhenTheCommandHasOptions() async throws {
        let setup = try await setup([
            [
                .toolCall(
                    id: "t1", title: "cat -n Personal/Diary.md", kind: "execute", status: "completed",
                    rawInput: ["command": "cat -n Personal/Diary.md", "description": "Personal/Diary.md"]),
                .toolUpdate(id: "t1", status: "completed", text: "1 Dear diary"),
            ]
        ])
        defer { finish(setup) }
        setup.settings.addExcludedFolder("Personal")
        #expect(await ask(setup, "Read it"))
        let item = try #require(rows(setup.panel).first?.items.first)
        #expect(item.input == nil && item.output == nil)
        let card = try #require(
            setup.panel.entries.compactMap { if case .toolCall(let card) = $0.kind { card } else { nil } }.first)
        #expect(card.detail == nil && card.input == nil)
        // Only what the step is described from is kept of the arguments.
        #expect(card.rawInput?["description"] == nil)
    }

    @Test func aStepThatLaterTurnsUnsafeLosesItsDetailAndItsOutput() async throws {
        let setup = try await setup([
            [
                .toolCall(
                    id: "t1", title: "cat Garden.md", kind: "execute", status: "in_progress",
                    rawInput: ["command": "cat Garden.md"]),
                .toolCall(
                    id: "t1", title: "cat Garden.md", kind: "execute", status: "in_progress",
                    rawInput: ["command": "cat Garden.md Personal/Diary.md"]),
                .toolUpdate(id: "t1", status: "completed", text: "1 Dear diary"),
            ]
        ])
        defer { finish(setup) }
        setup.settings.addExcludedFolder("Personal")
        #expect(await ask(setup, "Read it"))
        let item = try #require(rows(setup.panel).first?.items.first)
        #expect(item.input == nil && item.output == nil)
        let card = try #require(
            setup.panel.entries.compactMap { if case .toolCall(let card) = $0.kind { card } else { nil } }.first)
        #expect(card.detail == nil && card.input == nil && card.rawInput == nil)
    }
}
