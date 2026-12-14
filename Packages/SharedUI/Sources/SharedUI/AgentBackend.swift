import AgentKit
import Foundation

/// Who the conversation of the panel talks to (docs/08, "Dvě vrstvy").
public enum AgentBackend: Equatable, Hashable, Sendable {
    /// The direct API (Claude).
    case api
    /// The language model of this device (Apple Foundation Models): no key, nothing leaves the Mac.
    case onDevice
    /// An ACP agent of the settings, by its ID.
    case acp(String)
    /// A remote ACP agent of the settings (it runs on a server over a copy of the vault), by its ID.
    case remote(String)

    /// What a new window starts with: the default agent of the settings, or the provider of the settings (the API, or the device model) when it is gone.
    static func initial(_ settings: AgentSettings) -> AgentBackend {
        let chosen = settings.defaultAgentID.flatMap { id in
            settings.acpAgents.contains { $0.id == id } && settings.isAgentEnabled(AgentChoiceKey.acp(id)) ? id : nil
        }
        if let chosen { return .acp(chosen) }
        return settings.provider == .appleOnDevice ? .onDevice : .api
    }
}

/// An entry of the plan of an ACP agent.
public struct AgentPlanItem: Equatable, Sendable {
    public enum Status: String, Equatable, Sendable, Codable { case pending, inProgress, completed }
    public var content: String
    public var status: Status
}

/// A tool call of an ACP agent as the panel shows it.
public struct AgentToolCard: Equatable, Sendable, Identifiable {
    public enum Kind: String, Equatable, Sendable, Codable {
        case read, edit, delete, move, search, execute, think, fetch, other
    }
    /// `interrupted`: the turn ended before the agent reported the end of the call.
    public enum Status: String, Equatable, Sendable, Codable { case pending, running, completed, failed, interrupted }

    /// The ID the agent gave the call.
    public let id: String
    /// The agent's own words for what it does (shown as written).
    public var title: String
    public var kind: Kind
    public var status: Status
    /// A short piece of the result or the changed file.
    public var detail: String?
    /// Vault-relative paths the call touches.
    public var paths: [String]
    /// The name of the tool and its arguments as the agent sent them: the panel describes the step from them and does
    /// not show them.
    var name: String?
    var rawInput: JSONValue?
    /// Some text of the arguments named something the agent may not see (it stays so for the later updates).
    var rawUnsafe = false
    /// The paths of the call as the agent gave them (absolute, or relative to the vault).
    var locations: [String] = []
    /// What the call does in words, resolved when the update arrived (a path the agent may not see is not named).
    public var step: AgentStep?
    /// The command or the arguments for the detail of the line (`nil` for a step the agent may not see).
    public var input: String?
    /// Why the call failed, when the protocol or the app says (only the category, never the text of the error).
    public var failure: AgentStepFailure?
    /// The category of the last error the agent described, kept while the call is not failed yet (the update that
    /// ends the call may carry nothing).
    var reportedFailure: AgentStepFailure?
    /// The exit code of a shell call, when the agent reported it.
    public var exitCode: Int?
    /// The call may have read notes it does not name (a search, a command): a note protected later may be in the
    /// conversation (docs/16).
    var evidenceUnknown = false
}

/// `session/request_permission` as a card: the agent asks and offers choices (docs/08).
public struct AgentPermissionCard: Equatable, Sendable, Identifiable {
    public struct Option: Equatable, Sendable, Identifiable {
        public let id: String
        public let name: String
        /// The agent offers it as "allow" (once or always); the others reject.
        public let allows: Bool
    }

    public enum State: Equatable, Sendable {
        case pending
        /// The user chose this option.
        case chosen(optionID: String)
        /// Nobody answered: the turn was cancelled or the agent went away.
        case cancelled
    }

    public let id: UUID
    public var title: String
    public var kind: AgentToolCard.Kind
    public var options: [Option]
    public var state: State
    /// What the agent wants to run or touch (the command, the paths), shown so the person decides on more than the
    /// title the agent wrote. Untrusted text.
    public var detail: String?
}

extension AgentToolCard.Kind {
    init(_ kind: ACPToolKind?) {
        switch kind {
        case .read?: self = .read
        case .edit?: self = .edit
        case .delete?: self = .delete
        case .move?: self = .move
        case .search?: self = .search
        case .execute?: self = .execute
        case .think?: self = .think
        case .fetch?: self = .fetch
        default: self = .other
        }
    }
}
