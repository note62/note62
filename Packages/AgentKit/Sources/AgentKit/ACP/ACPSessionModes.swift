import Foundation

// The modes of an ACP session (`modes` in the answer to `session/new`, `session/set_mode`). Many agents have one that
// does not write (Claude Code "plan", Codex "read-only") and one that asks before every change ("default"), and some
// that write without asking ("acceptEdits", "bypassPermissions", "yolo"). Note62 asks the agent for the strictest mode
// that fits the permission level of the settings (docs/08, "Zápis mimo Note62"). The identifiers are **not verified**
// against the current releases of the agents; an agent whose modes are not recognized is not restricted, and the panel
// says so.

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

/// What the application wants of the mode of an agent.
public enum ACPModeIntent: Sendable, Equatable {
    /// The agent changes nothing (the permission level "Read").
    case readOnly
    /// The agent asks before every change (the levels "Drafts" and "Write").
    case askBeforeChange
}

/// The result of restricting the mode of a session.
public enum ACPModeRestriction: Sendable, Equatable {
    /// The session is in this mode, which fits the intent.
    case enforced(modeID: String)
    /// Nothing could be set: the agent has no modes, none of them is known to fit, or it refused. The agent may write
    /// without asking; only the answers to its permission requests and the list of its changes protect the notes.
    case notEnforced(Reason)

    public enum Reason: Sendable, Equatable {
        case noModes
        case noSuitableMode
        case refused
    }
}

enum ACPModePolicy {
    /// Modes that do not write, in the order of preference.
    static let readOnlyModes = ["read-only", "readonly", "read_only", "plan"]
    /// Modes in which every change needs an answer of the person (plus the read-only ones, which are stricter).
    static let askingModes = ["default", "ask", "manual"] + readOnlyModes

    static func accepts(_ modeID: String, intent: ACPModeIntent) -> Bool {
        (intent == .readOnly ? readOnlyModes : askingModes).contains(modeID.lowercased())
    }

    /// The mode to switch to: `nil` when the current one fits already. Fails when none of the modes is known to fit.
    static func choose(
        intent: ACPModeIntent, modes: ACPSessionModes?
    ) -> (switchTo: String?, result: ACPModeRestriction.Reason?) {
        guard let modes, !modes.available.isEmpty else { return (nil, .noModes) }
        let acceptable = intent == .readOnly ? readOnlyModes : askingModes
        func rank(_ id: String) -> Int? { acceptable.firstIndex(of: id.lowercased()) }
        if let current = modes.currentID, rank(current) != nil { return (nil, nil) }
        let best = modes.available.compactMap { mode in rank(mode.id).map { (mode.id, $0) } }.min { $0.1 < $1.1 }
        guard let best else { return (nil, .noSuitableMode) }
        return (best.0, nil)
    }
}

extension ACPClient {
    /// How many times a turn the agent is put back into its mode.
    static var maxModeRestores: Int { 3 }

    /// The modes the agent reported for the session.
    public func modes(of session: ACPSessionID) -> ACPSessionModes? { sessions[session]?.modes }

    /// Puts the session into the strictest mode that fits the intent (`session/set_mode`). A failure is not an error:
    /// it is told in the result, and the permission requests are still answered by the application.
    public func restrictMode(session sessionID: ACPSessionID, intent: ACPModeIntent) async -> ACPModeRestriction {
        guard let state = sessions[sessionID] else { return .notEnforced(.noModes) }
        sessions[sessionID]?.modeIntent = intent
        let choice = ACPModePolicy.choose(intent: intent, modes: state.modes)
        if let reason = choice.result { return .notEnforced(reason) }
        guard let target = choice.switchTo else { return .enforced(modeID: state.modes?.currentID ?? "") }
        do {
            _ = try await connection.request(
                "session/set_mode", ["sessionId": .string(sessionID), "modeId": .string(target)])
        } catch {
            return .notEnforced(.refused)
        }
        sessions[sessionID]?.modes?.currentID = target
        return .enforced(modeID: target)
    }

    /// Before every prompt: the mode of the session is the one that was asked for. A turn that ended with the agent
    /// in another mode (the loop of modes was stopped, a restore failed) must not start the next one there.
    func reapplyModeRestriction(_ sessionID: ACPSessionID) async {
        guard let state = sessions[sessionID], let intent = state.modeIntent, let current = state.modes?.currentID,
            !ACPModePolicy.accepts(current, intent: intent)
        else { return }
        sessions[sessionID]?.modeRestores = 0
        // Told only when the agent refused: one that has no suitable mode was reported when it started.
        if case .notEnforced(.refused) = await restrictMode(session: sessionID, intent: intent) {
            eventSink.yield(.modeLeft(mode: current, restored: false))
        }
    }

    /// The agent changed its mode (`current_mode_update`). When it left the one that was asked for, the client asks for
    /// it again and tells the application either way.
    func modeChanged(_ sessionID: ACPSessionID, to modeID: String) async {
        sessions[sessionID]?.modes?.currentID = modeID
        guard let intent = sessions[sessionID]?.modeIntent, !ACPModePolicy.accepts(modeID, intent: intent) else {
            return
        }
        // An agent that answers every request with another mode would be asked forever: a few tries, then the turn
        // is cancelled and the application is told.
        let tries = sessions[sessionID]?.modeRestores ?? 0
        sessions[sessionID]?.modeRestores = tries + 1
        guard tries < Self.maxModeRestores else {
            if tries == Self.maxModeRestores {
                eventSink.yield(.modeLoopStopped)
                await cancel(session: sessionID)
            }
            return
        }
        var restored = false
        if case .enforced = await restrictMode(session: sessionID, intent: intent) { restored = true }
        eventSink.yield(.modeLeft(mode: modeID, restored: restored))
    }
}
