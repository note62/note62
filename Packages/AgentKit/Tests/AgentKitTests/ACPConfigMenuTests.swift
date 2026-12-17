import Foundation
import Testing

@testable import AgentKit

/// Which options the menu of the model offers (#750): only the model and the effort.
@Suite("ACP menu of the model")
struct ACPConfigMenuTests {
    private static func select(
        _ id: String, category: String?, _ values: [String], current: String? = nil
    ) -> JSONValue {
        var option: JSONValue = [
            "type": "select", "id": .string(id), "name": .string(id.capitalized),
            "currentValue": .string(current ?? values[0]),
            "options": .array(values.map { ["value": .string($0), "name": .string($0.capitalized)] }),
        ]
        if let category, case .object(var fields) = option {
            fields["category"] = .string(category)
            option = .object(fields)
        }
        return option
    }

    private func menu(_ options: [JSONValue]) -> [String] {
        ACPConfigOption.menuOptions(ACPConfigOption.list(.array(options))).map(\.id)
    }

    /// Not captured from a real Claude Code: a shape built from the protocol (select options with and without a
    /// category: the model, the effort, two Off/On switches and the choice of a subagent).
    @Test func claudeCodeShapeKeepsOnlyTheModelAndTheEffort() {
        let options = [
            Self.select("agent", category: nil, ["default", "agentic-dev:reviewer", "ha-manager:ha-updater"]),
            Self.select("model", category: "model", ["opus", "sonnet"]),
            Self.select("fast_mode", category: nil, ["off", "on"]),
            Self.select("effort", category: "thought_level", ["low", "high"]),
            Self.select("auto_memory", category: "_memory", ["off", "on"]),
        ]
        #expect(menu(options) == ["model", "effort"])
    }

    @Test func aTierOfTheModelStaysWhenTheAgentAnnouncesItAsTheModelOrTheEffort() {
        // Copilot Fusion with a level (not captured: the capture had only `auto`).
        let options = [
            Self.select("model", category: "model", ["fusion", "auto"]),
            Self.select("fusion_level", category: "thought_level", ["standard", "high", "max"]),
            Self.select("variant", category: "_variant", ["a", "b"]),
        ]
        #expect(menu(options) == ["model", "fusion_level"])
    }

    @Test func anAgentWithoutCategoriesIsToldByTheIdOnlyWhenItIsUnambiguous() {
        let options = [
            Self.select("subagent", category: nil, ["a", "b"]),
            Self.select("Reasoning", category: nil, ["low", "high"]),
            Self.select("model", category: nil, ["a", "b"]),
            Self.select("effort", category: "_custom", ["low", "high"]),
        ]
        // The model first, then the effort; an id never makes a custom category into the effort.
        #expect(menu(options) == ["model", "Reasoning"])
    }

    @Test func anAgentWithNothingToOfferHasAnEmptyMenu() {
        #expect(menu([Self.select("flag", category: nil, ["off", "on"])]).isEmpty)
        #expect(menu([]).isEmpty)
    }

    @Test func theCapturedCopilotShapeHasOneAutoAndNoPermissions() {
        let options = ACPConfigOption.menuOptions(ACPConfigOption.list(ACPConfigTests.copilotOptions))
        #expect(options.map(\.id) == ["model"])
        #expect(options.first?.choices.map(\.value) == ["auto"])
        #expect(options.first?.isChoosable == false)
    }

    @Test func anOfferRememberedWithAValueTwiceLosesTheDuplicate() throws {
        // An offer saved by the version before #687 listed Copilot's `auto` twice.
        let stored = Data(
            """
            {"id":"model","name":"Model","category":"model","currentValue":"auto","choices":[
            {"value":"auto","name":"Auto","detail":"Let Copilot pick the best model"},
            {"value":"auto","name":"Auto","detail":"Auto"}]}
            """.utf8)
        let option = try JSONDecoder().decode(ACPConfigOption.self, from: stored)
        #expect(option.choices.map(\.value) == ["auto"])
        #expect(!option.isChoosable)
    }
}
