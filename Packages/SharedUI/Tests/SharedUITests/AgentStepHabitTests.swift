import AgentKit
import Foundation
import Testing

@testable import SharedUI

/// The steps of the tools for habits (#1052).
@Suite struct AgentStepHabitTests {
    private func describe(_ name: String, _ input: JSONValue) -> AgentStep {
        let visibility = AgentStepVisibility(
            root: URL(fileURLWithPath: "/vault", isDirectory: true), isHidden: { $0.hasPrefix("Private") },
            protectedNames: ["Private"])
        return AgentStepDescriber.describe(note62: name, input: input, visibility: visibility)
    }

    @Test func readingTheHabits() {
        #expect(describe("list_habits", [:]) == AgentStep(.listHabits))
        #expect(describe("get_habit", ["path": "Run.md"]) == AgentStep(.readHabit, [.note("Run")]))
        #expect(AgentStepText.title(describe("list_habits", [:]), state: .done) == "Loaded habits")
        #expect(AgentStepText.title(describe("get_habit", ["path": "Run.md"]), state: .done) == "Read habit “Run”")
    }

    @Test func checkingAndUncheckingSaysTheHabitAndTheDay() {
        let logged = describe("log_habit", ["path": "Run.md", "date": "2026-12-10", "note": "5 km"])
        #expect(logged.action == .logHabit)
        #expect(AgentStepText.title(logged, state: .done) == "Checked off habit “Run” for 2026-12-10")
        let today = describe("unlog_habit", ["path": "Run.md"])
        #expect(AgentStepText.title(today, state: .running) == "Unchecking habit “Run” for today")
    }

    @Test func nothingProtectedIsNamed() {
        #expect(describe("log_habit", ["path": "Run.md", "date": "Private"]).day == nil)
        #expect(describe("log_habit", ["path": "Private/Run.md"]).isProtected)
    }

    @Test func theNameOfTheToolAndTheDetail() {
        #expect(AgentStepDescriber.note62Tool(["mcp__note62__log_habit"]) == "log_habit")
        #expect(AgentSteps.directAction("unlog_habit") == .unlogHabit)
        let detail = AgentSteps.inputText(
            tool: "log_habit", input: ["path": "Run.md", "date": "2026-12-10", "note": "private words"])
        #expect(detail == "log_habit\npath: Run.md\ndate: 2026-12-10")
    }
}
