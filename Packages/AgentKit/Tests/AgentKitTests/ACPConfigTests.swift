import Foundation
import Testing

@testable import AgentKit

@Suite("ACP session configuration options")
struct ACPConfigTests {
    static let options = options(model: "fast")

    static func options(model: String) -> JSONValue {
        [
            [
                "id": "model", "name": "Model", "category": "model", "type": "select", "currentValue": .string(model),
                "options": [
                    ["value": "fast", "name": "Fast", "description": "Quick answers"],
                    ["value": "deep", "name": "Deep"],
                ],
            ],
            [
                "id": "effort", "name": "Thinking", "category": "thought_level", "type": "select",
                "currentValue": "low",
                "options": [
                    [
                        "group": "g", "name": "Levels",
                        "options": [["value": "low", "name": "Low"], ["value": "high", "name": "High"]],
                    ]
                ],
            ],
            ["id": "flag", "name": "Flag", "type": "boolean", "currentValue": true],
            ["name": "Broken"],
        ]
    }

    @Test func readsTheOptionsOfANewSessionAndSkipsWhatItCannotUse() async throws {
        let rig = try await ACPHarness.make(sessionExtra: ["configOptions": Self.options])
        let session = try await rig.openSession()
        let options = await rig.client.configOptions(session: session)
        #expect(options.map(\.id) == ["model", "effort"])
        let model = try #require(options.first)
        #expect(model.category == ACPConfigOption.modelCategory)
        #expect(model.currentName == "Fast")
        #expect(model.choices.map(\.value) == ["fast", "deep"])
        #expect(model.choices.first?.detail == "Quick answers")
        #expect(model.isChoosable)
        // Grouped values are flattened and keep their group.
        #expect(options[1].choices.map(\.value) == ["low", "high"])
        #expect(options[1].choices.first?.group == "Levels")
        await rig.client.shutdown()
    }

    @Test func anAgentWithoutOptionsHasNone() async throws {
        let rig = try await ACPHarness.make()
        let session = try await rig.openSession()
        #expect(await rig.client.configOptions(session: session).isEmpty)
        await rig.client.shutdown()
    }

    @Test func readsTheOptionsOfALoadedSession() async throws {
        let rig = try await ACPHarness.make(loadSession: true) { agent, method, rpc, _ in
            if method == "session/load" { await agent.reply(rpc, ["configOptions": Self.options]) }
        }
        _ = try await rig.client.initialize()
        try await rig.client.loadSession("old-1")
        #expect(await rig.client.configOptions(session: "old-1").map(\.id) == ["model", "effort"])
        await rig.client.shutdown()
    }

    @Test func setsAnOptionAndTakesTheListOfTheAnswer() async throws {
        let rig = try await ACPHarness.make(sessionExtra: ["configOptions": Self.options]) { agent, method, rpc, _ in
            guard method == "session/set_config_option" else { return }
            await agent.reply(rpc, ["configOptions": Self.options(model: "deep")])
        }
        let session = try await rig.openSession()
        let updated = try await rig.client.setConfigOption(session: session, option: "model", value: "deep")
        #expect(updated.first?.currentValue == "deep")
        #expect(await rig.client.configOptions(session: session).first?.currentValue == "deep")
        let request = try #require(await rig.agent.requests("session/set_config_option").first?["params"])
        #expect(request["sessionId"]?.stringValue == session)
        #expect(request["configId"]?.stringValue == "model")
        #expect(request["value"]?.stringValue == "deep")
        await rig.client.shutdown()
    }

    @Test func doesNotSendAValueTheAgentDidNotOffer() async throws {
        let rig = try await ACPHarness.make(sessionExtra: ["configOptions": Self.options])
        let session = try await rig.openSession()
        await #expect(throws: ACPError.unsupported("session/set_config_option")) {
            try await rig.client.setConfigOption(session: session, option: "model", value: "other")
        }
        await #expect(throws: ACPError.unsupported("session/set_config_option")) {
            try await rig.client.setConfigOption(session: session, option: "nope", value: "fast")
        }
        #expect(await rig.agent.requests("session/set_config_option").isEmpty)
        await rig.client.shutdown()
    }

    @Test func anAgentThatDoesNotKnowTheMethodLeavesTheOptionsAsTheyWere() async throws {
        let rig = try await ACPHarness.make(sessionExtra: ["configOptions": Self.options]) { agent, method, rpc, _ in
            if method == "session/set_config_option" { await agent.replyError(rpc, code: -32601, "Method not found") }
        }
        let session = try await rig.openSession()
        await #expect(throws: ACPError.rpc(code: -32601, message: "Method not found")) {
            try await rig.client.setConfigOption(session: session, option: "model", value: "deep")
        }
        #expect(await rig.client.configOptions(session: session).first?.currentValue == "fast")
        await rig.client.shutdown()
    }

    @Test func aConfigOptionUpdateReplacesTheListAndIsReported() async throws {
        let rig = try await ACPHarness.make(sessionExtra: ["configOptions": Self.options])
        let session = try await rig.openSession()
        await rig.agent.update(
            session, ["sessionUpdate": "config_option_update", "configOptions": Self.options(model: "deep")])
        await eventually("the update") {
            await rig.client.configOptions(session: session).first?.currentValue == "deep"
        }
        await eventually("the event") {
            await rig.log.updates().contains { if case .configOptions = $0 { true } else { false } }
        }
        await rig.client.shutdown()
    }

    // MARK: The older `models` and `session/set_model`

    static let effortOption: JSONValue = [
        "id": "effort", "name": "Thinking", "category": "thought_level", "type": "select", "currentValue": "low",
        "options": [["value": "low", "name": "Low"], ["value": "high", "name": "High"]],
    ]

    static let legacyModels: JSONValue = [
        "currentModelId": "gpt-a",
        "availableModels": [
            ["modelId": "gpt-a", "name": "GPT A", "description": "Small"],
            ["modelId": "gpt-b", "name": "GPT B"],
            ["name": "no id"],
        ],
    ]

    @Test func readsTheOlderModelsAsAModelOption() async throws {
        let rig = try await ACPHarness.make(sessionExtra: ["models": Self.legacyModels])
        let session = try await rig.openSession()
        let options = await rig.client.configOptions(session: session)
        let model = try #require(options.first)
        #expect(options.count == 1)
        #expect(model.category == ACPConfigOption.modelCategory)
        #expect(model.isLegacyModel)
        #expect(model.choices.map(\.value) == ["gpt-a", "gpt-b"])
        #expect(model.currentName == "GPT A")
        await rig.client.shutdown()
    }

    @Test func setsTheOlderModelWithSetModel() async throws {
        let rig = try await ACPHarness.make(sessionExtra: ["models": Self.legacyModels]) { agent, method, rpc, _ in
            if method == "session/set_model" { await agent.reply(rpc, [:]) }
        }
        let session = try await rig.openSession()
        let updated = try await rig.client.setConfigOption(session: session, option: "model", value: "gpt-b")
        #expect(updated.first?.currentValue == "gpt-b")
        let request = try #require(await rig.agent.requests("session/set_model").first?["params"])
        #expect(request["sessionId"]?.stringValue == session)
        #expect(request["modelId"]?.stringValue == "gpt-b")
        #expect(await rig.agent.requests("session/set_config_option").isEmpty)
        await rig.client.shutdown()
    }

    @Test func theOptionsOfTheAgentWinOverTheOlderModels() async throws {
        let rig = try await ACPHarness.make(
            sessionExtra: ["configOptions": Self.options, "models": Self.legacyModels])
        let session = try await rig.openSession()
        let options = await rig.client.configOptions(session: session)
        #expect(options.map(\.id) == ["model", "effort"])
        #expect(options.allSatisfy { !$0.isLegacyModel })
        await rig.client.shutdown()
    }

    @Test func anAgentThatDoesNotKnowSetModelLosesTheOlderModelOption() async throws {
        let rig = try await ACPHarness.make(sessionExtra: ["models": Self.legacyModels]) { agent, method, rpc, _ in
            if method == "session/set_model" { await agent.replyError(rpc, code: -32601, "Method not found") }
        }
        let session = try await rig.openSession()
        await #expect(throws: ACPError.rpc(code: -32601, message: "Method not found")) {
            try await rig.client.setConfigOption(session: session, option: "model", value: "gpt-b")
        }
        #expect(await rig.client.configOptions(session: session).isEmpty)
        await rig.client.shutdown()
    }

    @Test func aConfigOptionUpdateKeepsTheOlderModelOption() async throws {
        let rig = try await ACPHarness.make(sessionExtra: ["models": Self.legacyModels])
        let session = try await rig.openSession()
        await rig.agent.update(
            session, ["sessionUpdate": "config_option_update", "configOptions": [Self.effortOption]])
        await eventually("the update") { await rig.client.configOptions(session: session).count == 2 }
        let options = await rig.client.configOptions(session: session)
        #expect(options.map(\.id) == ["model", "effort"])
        #expect(options.first?.isLegacyModel == true)
        await rig.client.shutdown()
    }

    /// The shape Copilot CLI 1.0.125 announced in the response to `session/new` (trimmed to what matters, nothing
    /// personal in it): the same value `auto` twice, in `models` and in the `model` option.
    static let copilotModels: JSONValue = [
        "availableModels": [
            ["modelId": "auto", "name": "Auto", "description": "Let Copilot pick the best model"],
            [
                "modelId": "auto", "name": "Auto", "description": "Auto",
                "_meta": ["copilotUsage": "1x", "copilotEnablement": "enabled"],
            ],
        ],
        "currentModelId": "auto",
    ]
    static let copilotOptions: JSONValue = [
        [
            "type": "select", "id": "model", "name": "Model", "category": "model",
            "description": "The AI model Copilot uses to generate responses.", "currentValue": "auto",
            "options": [
                ["value": "auto", "name": "Auto", "description": "Let Copilot pick the best model", "_meta": .null],
                [
                    "value": "auto", "name": "Auto", "description": "Auto",
                    "_meta": ["copilotUsage": "1x", "copilotEnablement": "enabled"],
                ],
            ],
        ],
        [
            "type": "select", "id": "allow_all", "name": "Permissions", "category": "permissions",
            "currentValue": "off",
            "options": [["value": "off", "name": "Manual"], ["value": "on", "name": "Allow All"]],
        ],
    ]

    @Test func aValueListedTwiceIsOneChoiceInTheOptionsOfTheAgent() async throws {
        let rig = try await ACPHarness.make(
            sessionExtra: ["configOptions": Self.copilotOptions, "models": Self.copilotModels])
        let session = try await rig.openSession()
        let model = try #require(await rig.client.configOptions(session: session).first)
        #expect(model.choices.map(\.value) == ["auto"])
        #expect(model.choices.first?.detail == "Let Copilot pick the best model")
        #expect(!model.isChoosable)
        await rig.client.shutdown()
    }

    @Test func aValueListedTwiceIsOneChoiceInTheOlderModels() async throws {
        let rig = try await ACPHarness.make(sessionExtra: ["models": Self.copilotModels])
        let session = try await rig.openSession()
        let model = try #require(await rig.client.configOptions(session: session).first)
        #expect(model.isLegacyModel)
        #expect(model.choices.map(\.value) == ["auto"])
        await rig.client.shutdown()
    }

    @Test func whatTheCopyOfAValueSaysDifferentlyIsAddedToItsDetail() {
        let first = ACPConfigChoice(value: "a", name: "A", detail: "First", group: "G")
        let second = ACPConfigChoice(value: "a", name: "A", detail: "Second", group: nil)
        let same = ACPConfigChoice(value: "a", name: "A", detail: "First", group: nil)
        let other = ACPConfigChoice(value: "b", name: "B", detail: nil, group: nil)
        let merged = ACPConfigChoice.deduplicated([first, second, same, other])
        #expect(merged.map(\.value) == ["a", "b"])
        #expect(merged[0].detail == "First · Second")
        #expect(merged[0].group == "G")
    }

    @Test func aTierOfAModelIsAnOptionOfItsOwnAndAnOptionIdIsListedOnce() async throws {
        // Not captured from Copilot (the sample had no Fusion): a model with a tier as the protocol allows it.
        let options: JSONValue = [
            [
                "id": "model", "name": "Model", "category": "model", "type": "select", "currentValue": "fusion",
                "options": [["value": "fusion", "name": "Copilot Fusion"], ["value": "gpt", "name": "GPT"]],
            ],
            [
                "id": "tier", "name": "Tier", "category": "_tier", "type": "select", "currentValue": "standard",
                "options": [
                    ["value": "standard", "name": "Standard"], ["value": "high", "name": "High"],
                    ["value": "max", "name": "Max"],
                ],
            ],
            [
                "id": "tier", "name": "Tier again", "type": "select", "currentValue": "x",
                "options": [["value": "x", "name": "X"], ["value": "y", "name": "Y"]],
            ],
        ]
        let rig = try await ACPHarness.make(sessionExtra: ["configOptions": options])
        let session = try await rig.openSession()
        let listed = await rig.client.configOptions(session: session)
        #expect(listed.map(\.id) == ["model", "tier"])
        #expect(listed[1].choices.map(\.name) == ["Standard", "High", "Max"])
        await rig.client.shutdown()
    }

    @Test func anOptionOfThePermissionsCategoryIsNeverSetByTheClient() async throws {
        let rig = try await ACPHarness.make(sessionExtra: ["configOptions": Self.copilotOptions])
        let session = try await rig.openSession()
        var refused = false
        do {
            _ = try await rig.client.setConfigOption(session: session, option: "allow_all", value: "on")
        } catch {
            refused = true
        }
        #expect(refused)
        #expect(await rig.agent.requests("session/set_config_option").isEmpty)
        await rig.client.shutdown()
    }

    @Test func anOptionOfTheModeCategoryIsNeverSetByTheClient() async throws {
        let modeOption: JSONValue = [
            [
                "id": "permissions", "name": "Permissions", "category": "mode", "type": "select",
                "currentValue": "ask",
                "options": [["value": "ask", "name": "Ask"], ["value": "bypass", "name": "Bypass"]],
            ]
        ]
        let rig = try await ACPHarness.make(sessionExtra: ["configOptions": modeOption])
        let session = try await rig.openSession()
        var refused = false
        do {
            _ = try await rig.client.setConfigOption(session: session, option: "permissions", value: "bypass")
        } catch {
            refused = true
        }
        #expect(refused)
        #expect(await rig.agent.requests("session/set_config_option").isEmpty)
        await rig.client.shutdown()
    }
}
