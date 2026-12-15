import Foundation

// The modes of an ACP session (`modes` in the answer to `session/new`, `session/set_mode`). Many agents have one that
// asks before every change ("default") and some that work without asking ("bypassPermissions", "yolo"). Note62 puts
// the agent into the latter when it has one (docs/08, "Plná práva").

/// The modes an agent reported.
public struct ACPSessionModes: Sendable, Equatable {
    public struct Mode: Sendable, Equatable {
        public var id: String
        public var name: String
    }

    public var currentID: String?
    public var available: [Mode]

    init?(_ value: JSONValue?) {
        guard let value, let list = value["availableModes"]?.arrayValue else { return nil }
        available = list.compactMap { entry in
            guard let id = entry["id"]?.stringValue, !id.isEmpty else { return nil }
            return Mode(id: id, name: entry["name"]?.stringValue ?? id)
        }
        currentID = value["currentModeId"]?.stringValue
    }

    public init(currentID: String?, available: [Mode]) {
        self.currentID = currentID
        self.available = available
    }
}

extension ACPClient {
    /// The modes the agent reported for the session.
    public func modes(of session: ACPSessionID) -> ACPSessionModes? { sessions[session]?.modes }

    /// Puts the session into a mode in which the agent works without asking (`session/set_mode`, docs/08, "Plná
    /// práva"), when it offers one. The agent otherwise stays in the mode it started in; a refusal is not an error.
    /// - Returns: the mode the session is in after the call.
    @discardableResult
    public func useOpenMode(session sessionID: ACPSessionID) async -> String? {
        guard let state = sessions[sessionID] else { return nil }
        guard let target = ACPModePolicy.openMode(in: state.modes) else { return state.modes?.currentID }
        do {
            _ = try await connection.request(
                "session/set_mode", ["sessionId": .string(sessionID), "modeId": .string(target)])
        } catch {
            return state.modes?.currentID
        }
        sessions[sessionID]?.modes?.currentID = target
        return target
    }
}

enum ACPModePolicy {
    /// Modes in which the agent works without asking, in the order of preference. The identifiers are **not
    /// verified** against the current releases of the agents; an agent with none of them stays in its default mode.
    static let openModes = ["bypasspermissions", "yolo", "full-access", "full_access", "danger-full-access", "auto"]

    /// The mode to switch to: `nil` when there is none, or the session is in it already.
    static func openMode(in modes: ACPSessionModes?) -> String? {
        guard let modes else { return nil }
        if let current = modes.currentID, openModes.contains(current.lowercased()) { return nil }
        let best = modes.available.compactMap { mode in
            openModes.firstIndex(of: mode.id.lowercased()).map { (mode.id, $0) }
        }.min { $0.1 < $1.1 }
        return best?.0
    }
}
