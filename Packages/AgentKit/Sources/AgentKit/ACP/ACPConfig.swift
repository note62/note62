import Foundation

// Session configuration options of the Agent Client Protocol (agentclientprotocol.com/protocol/session-config-options):
// the agent announces them as `configOptions` in the responses of `session/new` and `session/load` (and in the
// `config_option_update` notification), the client changes one with `session/set_config_option` and gets the whole
// list back. Parsed by hand, so an option of a type or a category this client does not know is only skipped.

/// One value of a `select` option.
public struct ACPConfigChoice: Sendable, Equatable, Identifiable {
    public var value: String
    public var name: String
    public var detail: String?
    /// The name of the group the agent put the value in, if it grouped them.
    public var group: String?
    public var id: String { value }
}

/// A `select` option of a session: the model, the level of thinking and others.
public struct ACPConfigOption: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var detail: String?
    /// `model`, `thought_level`, `mode`, ... or a custom name starting with `_`; `nil` when the agent gave none.
    public var category: String?
    public var currentValue: String
    public var choices: [ACPConfigChoice]

    public static let modelCategory = "model"
    public static let effortCategory = "thought_level"

    /// The name of the current value (the value itself when the agent does not list it).
    public var currentName: String { choices.first { $0.value == currentValue }?.name ?? currentValue }

    /// Whether the user has something to choose from.
    public var isChoosable: Bool { choices.count > 1 }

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
        self.choices = choices
    }

    /// The options of a response or notification; what is not a usable `select` is left out.
    static func list(_ value: JSONValue?) -> [ACPConfigOption] {
        (value?.arrayValue ?? []).compactMap(ACPConfigOption.init)
    }
}

extension ACPConfigChoice {
    fileprivate init?(_ value: JSONValue, group: String?) {
        guard let raw = value["value"]?.stringValue, let name = value["name"]?.stringValue else { return nil }
        self.init(value: raw, name: name, detail: value["description"]?.stringValue, group: group)
    }
}

extension ACPClient {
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
            known.choices.contains(where: { $0.value == value })
        else { throw ACPError.unsupported("session/set_config_option") }
        let params: JSONValue = ["sessionId": .string(sessionID), "configId": .string(option), "value": .string(value)]
        let result = try await connection.request("session/set_config_option", params)
        let updated = ACPConfigOption.list(result["configOptions"])
        guard !updated.isEmpty else {
            throw ACPError.malformed("The response to session/set_config_option has no options.")
        }
        sessions[sessionID]?.configOptions = updated
        return updated
    }
}
