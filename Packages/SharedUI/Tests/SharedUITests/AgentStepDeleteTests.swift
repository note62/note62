import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

extension AgentStepTests {
    @Test func theDeleteToolsOfNote62() {
        func describe(_ name: String, _ input: JSONValue) -> AgentStep {
            AgentStepDescriber.describe(note62: name, input: input, visibility: Self.visibility())
        }
        let note = describe("delete_note", ["path": "Old/Plan.md"])
        #expect(note == AgentStep(.deleteNote, [.note("Old/Plan")]))
        #expect(AgentStepText.title(note, state: .running) == "Deleting note “Old/Plan”")
        #expect(AgentStepText.title(note, state: .done) == "Deleted note “Old/Plan”")
        let file = describe("delete_file", ["path": "attachments/photo.png"])
        #expect(file.action == .deleteNote && file.targets.count == 1)
        #expect(AgentStepText.title(file, state: .running).hasPrefix("Deleting "))
        #expect(describe("delete_note", ["path": "Private/Plan.md"]).isProtected)
        // Recognized by its name in the MCP form, and never shown with the text of a note.
        #expect(AgentStepDescriber.note62Tool(["mcp__note62__delete_note"]) == "delete_note")
        #expect(AgentStepDescriber.note62Tool(["note62: delete_file"]) == "delete_file")
        #expect(AgentSteps.directAction("delete_note") == .deleteNote)
        #expect(AgentSteps.directAction("delete_file") == .deleteNote)
    }

    @Test func theStructureToolsOfNote62() {
        func describe(_ name: String, _ input: JSONValue) -> AgentStep {
            AgentStepDescriber.describe(note62: name, input: input, visibility: Self.visibility())
        }
        for tool in ["write_note", "insert_into_note", "set_properties"] {
            let step = describe(tool, ["path": "Plan.md", "content": "tajný text", "text": "tajný text"])
            #expect(step == AgentStep(.editNote, [.note("Plan")]), "\(tool)")
            #expect(AgentStepText.title(step, state: .running) == "Editing note “Plan”")
            #expect(AgentSteps.directAction(tool) == .editNote)
            #expect(AgentStepDescriber.note62Tool(["mcp__note62__" + tool]) == tool)
        }
        let outline = describe("get_outline", ["path": "Plan.md"])
        #expect(outline == AgentStep(.readNote, [.note("Plan")]))
        #expect(AgentSteps.directAction("get_outline") == .readNote)
        #expect(describe("set_properties", ["path": "Private/Plan.md"]).isProtected)
    }
}
