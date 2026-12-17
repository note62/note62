import Foundation

// Session configuration options of the Agent Client Protocol (agentclientprotocol.com/protocol/session-config-options):
// the agent announces them as `configOptions` in the responses of `session/new` and `session/load` (and in the
// `config_option_update` notification), the client changes one with `session/set_config_option` and gets the whole
// list back. Parsed by hand, so an option of a type or a category this client does not know is only skipped.

/// One value of a `select` option.
public struct ACPConfigChoice: Sendable, Equatable, Identifiable, Codable {
    public var value: String
    public var name: String
    public var detail: String?
    /// The name of the group the agent put the value in, if it grouped them.
    public var group: String?
    public var id: String { value }
}

/// A `select` option of a session: the model, the level of thinking and others.
public struct ACPConfigOption: Sendable, Equatable, Identifiable, Codable {
    public var id: String
    public var name: String
    public var detail: String?
    /// `model`, `thought_level`, `mode`, ... or a custom name starting with `_`; `nil` when the agent gave none.
    public var category: String?
    public var currentValue: String
    public var choices: [ACPConfigChoice]
    /// The model of the older, removed API (`models` in the response, `session/set_model`): an agent that has no
    /// option of the category `model` may still announce its models this way (e.g. adapters of Codex).
    public internal(set) var isLegacyModel = false

    private enum CodingKeys: String, CodingKey {
        case id, name, detail, category, currentValue, choices, isLegacyModel
    }

    /// Decodes an option the panel remembered (settings of an older version have none; what is missing is skipped).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        detail = try container.decodeIfPresent(String.self, forKey: .detail)
        category = try container.decodeIfPresent(String.self, forKey: .category)
        currentValue = try container.decode(String.self, forKey: .currentValue)
        // An offer remembered before the duplicates were dropped may list a value twice (Copilot's "Auto").
        choices = ACPConfigChoice.deduplicated(try container.decode([ACPConfigChoice].self, forKey: .choices))
        isLegacyModel = try container.decodeIfPresent(Bool.self, forKey: .isLegacyModel) ?? false
    }

    public static let modelCategory = "model"
    public static let effortCategory = "thought_level"
    public static let modeCategory = "mode"
    /// The approval of tools (Copilot's `allow_all`): not in the list of the protocol, but like the mode it is the
    /// application's to decide, so the menu of the model does not offer it.
    public static let permissionsCategory = "permissions"

    /// The name of the current value (the value itself when the agent does not list it).
    public var currentName: String { choices.first { $0.value == currentValue }?.name ?? currentValue }

    /// Whether the user has something to choose from.
    public var isChoosable: Bool { choices.count > 1 }

    init(
        id: String, name: String, detail: String?, category: String?, currentValue: String, choices: [ACPConfigChoice]
    ) {
        self.id = id
        self.name = name
        self.detail = detail
        self.category = category
        self.currentValue = currentValue
        self.choices = choices
    }

    init?(_ value: JSONValue) {
        guard let id = value["id"]?.stringValue, !id.isEmpty, let name = value["name"]?.stringValue,
            let current = value["currentValue"]?.stringValue
        else { return nil }
        // Only `select` exists unless the client advertises more (it does not).
        if let type = value["type"]?.stringValue, type != "select" { return nil }
        var choices: [ACPConfigChoice] = []
        for entry in value["options"]?.arrayValue ?? [] {
            if let nested = entry["options"]?.arrayValue {
                let group = entry["name"]?.stringValue ?? entry["group"]?.stringValue
                choices += nested.compactMap { ACPConfigChoice($0, group: group) }
            } else if let choice = ACPConfigChoice(entry, group: nil) {
                choices.append(choice)
            }
        }
        self.id = id
        self.name = name
        detail = value["description"]?.stringValue
        category = value["category"]?.stringValue
        currentValue = current
        self.choices = ACPConfigChoice.deduplicated(choices)
    }

    /// The options of the response to `session/new` or `session/load`. The options of the agent win; only when it has
    /// none of the category `model` its `models` (`availableModels` of `modelId` and `name`, `currentModelId`) become
    /// one option, set with `session/set_model`.
    static func list(response: JSONValue?) -> [ACPConfigOption] {
        let options = list(response?["configOptions"])
        guard !options.contains(where: { $0.category == modelCategory }), let legacy = legacyModel(response?["models"])
        else { return options }
        return [legacy] + options
    }

    /// The list of a `config_option_update` (which knows nothing of `models`): the legacy model option stays.
    static func merged(update: [ACPConfigOption], previous: [ACPConfigOption]) -> [ACPConfigOption] {
        guard let legacy = previous.first(where: \.isLegacyModel),
            !update.contains(where: { $0.category == modelCategory })
        else { return update }
        return [legacy] + update
    }

    private static func legacyModel(_ value: JSONValue?) -> ACPConfigOption? {
        guard let current = value?["currentModelId"]?.stringValue else { return nil }
        let choices = (value?["availableModels"]?.arrayValue ?? []).compactMap { entry -> ACPConfigChoice? in
            guard let id = entry["modelId"]?.stringValue, !id.isEmpty else { return nil }
            return ACPConfigChoice(
                value: id, name: entry["name"]?.stringValue ?? id, detail: entry["description"]?.stringValue,
                group: nil)
        }
        guard !choices.isEmpty else { return nil }
        var option = ACPConfigOption(
            id: "model", name: "Model", detail: nil, category: modelCategory, currentValue: current,
            choices: ACPConfigChoice.deduplicated(choices))
        option.isLegacyModel = true
        return option
    }

    /// The options of a response or notification; what is not a usable `select` is left out.
    static func list(_ value: JSONValue?) -> [ACPConfigOption] {
        // An id is one option: a second one with the same id could not be told from the first when it is set.
        var seen: Set<String> = []
        return (value?.arrayValue ?? []).compactMap(ACPConfigOption.init).filter { seen.insert($0.id).inserted }
    }
}

extension ACPConfigChoice {
    /// One choice per value: an agent can list the same value twice (Copilot announces "Auto" twice, once with a
    /// description of its own and once with the usage), and a value is what is sent back, so the two are one choice.
    /// The first keeps its place, name and description; what the later copy says differently is added to the
    /// description, so nothing the agent said is lost.
    static func deduplicated(_ choices: [ACPConfigChoice]) -> [ACPConfigChoice] {
        var result: [ACPConfigChoice] = []
        for choice in choices {
            guard let index = result.firstIndex(where: { $0.value == choice.value }) else {
                result.append(choice)
                continue
            }
            let first = result[index]
            // A description that only repeats the name ("Auto" for "Auto") says nothing new.
            guard let extra = choice.detail, !extra.isEmpty, extra != choice.name, extra != first.name,
                !(first.detail ?? "").components(separatedBy: " · ").contains(extra)
            else { continue }
            result[index].detail = first.detail.map { "\($0) · \(extra)" } ?? extra
        }
        return result
    }

    fileprivate init?(_ value: JSONValue, group: String?) {
        guard let raw = value["value"]?.stringValue, let name = value["name"]?.stringValue else { return nil }
        self.init(value: raw, name: name, detail: value["description"]?.stringValue, group: group)
    }
}

extension ACPClient {
    /// `config_option_update`: keeps the list of the session (the legacy model stays) and passes the merged one on.
    /// Returns whether `update` was one.
    func handleConfigOptionsUpdate(_ update: ACPSessionUpdate, sessionID: ACPSessionID) -> Bool {
        guard case .configOptions(let options) = update else { return false }
        let merged = ACPConfigOption.merged(update: options, previous: sessions[sessionID]?.configOptions ?? [])
        sessions[sessionID]?.configOptions = merged
        eventSink.yield(.update(sessionID: sessionID, .configOptions(merged)))
        return true
    }

    /// The options the agent announced for the session and their current values (empty when it announced none).
    public func configOptions(session sessionID: ACPSessionID) -> [ACPConfigOption] {
        sessions[sessionID]?.configOptions ?? []
    }

    /// `session/set_config_option`: sets an option and returns the whole list with the new values (a change can
    /// change other options). Throws `ACPError.unsupported` for an option the agent did not announce or a value it
    /// does not list, and the error of the agent when it refuses (an agent that does not know the method answers
    /// "method not found"); the caller keeps what it had.
    @discardableResult
    public func setConfigOption(
        session sessionID: ACPSessionID, option: String, value: String
    ) async throws -> [ACPConfigOption] {
        guard initializeResult != nil else { throw ACPError.notInitialized }
        guard let state = sessions[sessionID] else { throw ACPError.unknownSession(sessionID) }
        guard let known = state.configOptions.first(where: { $0.id == option }),
            known.choices.contains(where: { $0.value == value }),
            // The mode is the application's to set (`restrictMode`): an option of that category would widen it.
            known.category != ACPConfigOption.modeCategory, known.category != ACPConfigOption.permissionsCategory
        else { throw ACPError.unsupported("session/set_config_option") }
        if known.isLegacyModel {
            // Answers `{}`; an agent that does not know the method answers "method not found" (the caller ignores it).
            do {
                _ = try await connection.request(
                    "session/set_model", ["sessionId": .string(sessionID), "modelId": .string(value)])
            } catch let error as ACPError {
                if case .rpc(let code, _, _) = error, code == ACPErrorCode.methodNotFound {
                    // The agent announced models it cannot set: nothing is left to choose from.
                    sessions[sessionID]?.configOptions.removeAll { $0.isLegacyModel }
                }
                throw error
            }
            var updated = sessions[sessionID]?.configOptions ?? []
            if let index = updated.firstIndex(where: { $0.id == option }) { updated[index].currentValue = value }
            sessions[sessionID]?.configOptions = updated
            return updated
        }
        let params: JSONValue = ["sessionId": .string(sessionID), "configId": .string(option), "value": .string(value)]
        let result = try await connection.request("session/set_config_option", params)
        let updated = ACPConfigOption.merged(
            update: ACPConfigOption.list(result["configOptions"]), previous: state.configOptions)
        guard !updated.isEmpty else {
            throw ACPError.malformed("The response to session/set_config_option has no options.")
        }
        sessions[sessionID]?.configOptions = updated
        return updated
    }
}
