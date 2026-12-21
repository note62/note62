import AgentKit
import Foundation

// The agent picker of the panel header (docs/08, docs/09, #1041): the enabled agents in three groups, each named with
// where it runs. Switching to another agent keeps the conversation: the new agent gets it as text (`handOver`).

/// Where an agent of the picker runs; the groups of the menu, in this order.
public enum AgentPickerGroup: CaseIterable, Hashable, Sendable {
    /// A program on this Mac (ACP).
    case local
    /// A provider of the direct API.
    case api
    /// An agent of note62d on the server.
    case server

    public init(_ choice: AgentStartChoice) {
        switch choice {
        case .acp: self = .local
        case .provider: self = .api
        case .remote: self = .server
        }
    }

    /// The heading of the group in the menu.
    public var title: String {
        switch self {
        case .local: String(localized: "On this Mac")
        case .api: String(localized: "Via API")
        case .server: String(localized: "On the server")
        }
    }

    /// The name of an agent with where it runs, "Claude (local)".
    public func label(_ name: String) -> String {
        switch self {
        case .local: String(localized: "\(name) (local)")
        case .api: String(localized: "\(name) (API)")
        case .server: String(localized: "\(name) (server)")
        }
    }
}

/// One group of the picker with its agents; a group without agents is left out.
public struct AgentPickerSection: Hashable, Sendable {
    public var group: AgentPickerGroup
    public var choices: [AgentStartChoice]
}

/// Why the agent of the conversation has no Note62 tools (the warning strip under the header gives it).
public enum NoteToolsMissingReason: Equatable, Sendable {
    /// Note62 had nothing to give when the session started (no index yet, or the server could not start).
    case notOffered
    /// The agent cannot connect to this kind of MCP server.
    case agentCannotUseThem
    /// A server agent: it works with the files of the server's copy of the vault (#1088).
    case serverAgent
}

extension AgentPanelModel {
    /// The groups of the picker: the agents a conversation can go to (`startChoices`), only the enabled ones.
    public func pickerSections(isFound: (String) -> Bool) -> [AgentPickerSection] {
        let choices = startChoices(isFound: isFound)
        return AgentPickerGroup.allCases.compactMap { group in
            let members = choices.filter { AgentPickerGroup($0) == group }
            return members.isEmpty ? nil : AgentPickerSection(group: group, choices: members)
        }
    }

    /// The name of an agent of the picker, without where it runs.
    public func pickerName(_ choice: AgentStartChoice) -> String {
        switch choice {
        case .provider(let provider): provider.agentName
        case .acp(let id): acpAgentTitle(id)
        case .remote(let id): remoteAgentTitle(id)
        }
    }

    /// The label of an agent in the picker, "Claude (local)". A provider has its own title, "Anthropic (API)" (#1040),
    /// so it gets no second suffix.
    public func pickerLabel(_ choice: AgentStartChoice) -> String {
        if case .provider(let provider) = choice { return provider.panelTitle }
        return AgentPickerGroup(choice).label(pickerName(choice))
    }

    /// The agent of the conversation as a choice of the picker.
    public var currentChoice: AgentStartChoice {
        switch backend {
        case .api: .provider(provider)
        case .acp(let id): .acp(id)
        case .remote(let id): .remote(id)
        }
    }

    /// What the picker of the header shows: the agent of the conversation with where it runs.
    public var currentAgentLabel: String {
        if recipientGone { return currentAgentName }
        return pickerLabel(currentChoice)
    }

    /// Switches the conversation to `choice` and keeps it: the messages stay, the new agent gets them as text with
    /// the next message (the hand-over and its limit). Choosing the agent of the conversation changes nothing.
    public func switchAgent(to choice: AgentStartChoice) {
        guard !isCurrent(choice) || recipientGone else { return }
        select(choice)
        agentStarted = true
    }

    /// Starts a new conversation with the agent of the current one (the header's "New Conversation").
    public func startNewConversation() {
        guard canStartNewConversation else { return }
        startConversation(with: currentChoice)
    }

    /// Whether "New Conversation" has something to do: an agent runs with a conversation (or a turn) under way. A
    /// conversation whose agent is gone goes on through the picker first.
    public var canStartNewConversation: Bool {
        showsAgentIdentity && !recipientGone && (!entries.isEmpty || isRunning)
    }

    /// Why the agent has no Note62 tools; `nil` while it has them or no session has started.
    public var noteToolsMissing: NoteToolsMissingReason? {
        guard hasNoteTools == false else { return nil }
        if case .remote = backend { return .serverAgent }
        return noteToolsRefused ? .agentCannotUseThem : .notOffered
    }
}
