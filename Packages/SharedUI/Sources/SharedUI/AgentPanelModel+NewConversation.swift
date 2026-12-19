import Foundation

// Choosing the agent happens only when a conversation starts (docs/08, docs/09): the header has no picker, its "+"
// starts a new conversation with the agent the person picks. This file holds that rule, and the export of the
// conversation into a note.

/// An agent a new conversation can start with: a provider of the direct API or an
/// ACP agent of the settings, or a remote agent (it needs the network, not a program on this device).
public enum AgentStartChoice: Hashable, Sendable {
    case provider(ProviderChoice)
    case acp(String)
    case remote(String)
}

/// What the "+" of the header does, by how many agents are offered.
public enum NewConversationPlan: Equatable, Sendable {
    /// No agent is set up: the panel points to the settings.
    case needsSetup
    /// One agent: the new conversation starts with it at once.
    case startWith(AgentStartChoice)
    /// More agents: the person chooses from a menu.
    case choose([AgentStartChoice])

    public init(choices: [AgentStartChoice]) {
        switch choices.count {
        case 0: self = .needsSetup
        case 1: self = .startWith(choices[0])
        default: self = .choose(choices)
        }
    }
}

extension AgentPanelModel {
    /// The agents a new conversation can start with: the providers that are on and set up, and the ACP agents that
    /// are on and that `isFound` says the Mac has (the view knows the search path of programs), and the remote agents
    /// that are on.
    public func startChoices(isFound: (String) -> Bool) -> [AgentStartChoice] {
        let providers = providerChoices.map(AgentStartChoice.provider)
        let agents = acpChoices.compactMap { choice -> AgentStartChoice? in
            guard case .acp(let id) = choice, isFound(id) else { return nil }
            return .acp(id)
        }
        let remote = remoteChoices.compactMap { choice -> AgentStartChoice? in
            if case .remote(let id) = choice { .remote(id) } else { nil }
        }
        return providers + agents + remote
    }

    /// Ends the conversation and starts a new one with `choice`. A conversation never goes on with another agent or
    /// provider: the one that was open stays in the history, and the new one starts empty.
    /// It is also what the start button of the empty panel does: the agent runs from here (#902).
    public func startConversation(with choice: AgentStartChoice) {
        resetConversation(notice: nil)
        select(choice)
        agentStarted = true
    }

    private func select(_ choice: AgentStartChoice) {
        switch choice {
        case .provider(let provider): selectProvider(provider)
        case .acp(let id): selectBackend(.acp(id))
        case .remote(let id): selectBackend(.remote(id))
        }
    }

    /// Whether the open conversation was held with an agent that is gone from the settings: it is shown for reading and
    /// waits for the person to choose who it goes on with (`continueConversation(with:)`).
    public var awaitsRecipient: Bool { recipientGone }

    /// Hands the open conversation to `choice` and keeps it: the messages stay on screen and the agent gets them with
    /// the next message. This is what a conversation without its recipient needs, unlike `startConversation(with:)`,
    /// which ends it. Without a missing recipient it starts a new conversation, like `startConversation(with:)`.
    public func continueConversation(with choice: AgentStartChoice) {
        guard recipientGone else {
            startConversation(with: choice)
            return
        }
        select(choice)
        agentStarted = true
    }

    /// Whether the conversation runs with this agent (a new conversation with it would change nothing).
    public func isCurrent(_ choice: AgentStartChoice) -> Bool {
        switch choice {
        case .provider(let provider): isSelected(provider)
        case .acp(let id): backend == .acp(id)
        case .remote(let id): backend == .remote(id)
        }
    }

    /// Whether the conversation has a message to save as a note.
    public var canSaveConversation: Bool {
        entries.contains {
            switch $0.kind {
            case .user, .assistant: true
            default: false
            }
        }
    }

    /// What the conversation holds for a note, taken on the main actor; making the text of it (``render()``) is pure
    /// and so can run anywhere.
    struct ConversationExportInput: Sendable {
        var name: String
        var parts: [AgentExportPart]
        var labels: AgentExportLabels
        var date: Date
        var timeZone: TimeZone

        func render() -> String {
            AgentConversationExport.markdown(parts: parts, labels: labels, date: date, timeZone: timeZone)
        }
    }

    func conversationExportInput(at date: Date, timeZone: TimeZone) -> ConversationExportInput? {
        guard canSaveConversation else { return nil }
        var parts: [AgentExportPart] = []
        for line in stepLines(entries) {
            switch line {
            case .steps(let row):
                parts += row.items.map { .step(AgentConversationExport.stepText($0)) }
            case .entry(let entry):
                switch entry.kind {
                case .user(let text, _, _): parts.append(.user(text))
                case .assistant(let text) where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
                    parts.append(.agent(text))
                default: break
                }
            }
        }
        let agent = currentAgentName
        let labels = AgentExportLabels(
            title: String(localized: "Conversation with \(agent)"), agentName: agent,
            userHeading: String(localized: "You"), agentHeading: agent)
        return ConversationExportInput(
            name: AgentConversationExport.noteName(agent: agent, date: date, timeZone: timeZone), parts: parts,
            labels: labels, date: date, timeZone: timeZone)
    }

    /// The conversation as a note for the Inbox: the file name (without `.md`) and the text. `nil` without messages.
    /// Only what the conversation shows goes in: the messages, and the name and target of each step.
    public func conversationExport(at date: Date, timeZone: TimeZone = .current) -> (name: String, text: String)? {
        conversationExportInput(at: date, timeZone: timeZone).map { ($0.name, $0.render()) }
    }

    /// Saves the conversation as a new note in the folder of the agent of this vault (Nastavení › Agent; `Inbox/Agent`
    /// by default), see ``VaultSession/saveAgentOutput(name:text:folder:excludedFolders:)``. `nil` without messages.
    /// The text of a long conversation is made off the main thread.
    @discardableResult
    public func saveConversation(
        to session: VaultSession, at date: Date, timeZone: TimeZone = .current
    ) async throws -> CapturedNote? {
        guard let input = conversationExportInput(at: date, timeZone: timeZone) else { return nil }
        // The folder and the excluded folders are the ones of the click, not of when the text is done.
        let settings = effective
        let text = await OffMain.job { input.render() }.value
        return try await session.saveAgentOutput(
            name: input.name, text: text, folder: settings.outputFolder, excludedFolders: settings.excludedFolders)
    }

    /// Whether the conversation of the panel is in the history (and so can be deleted from the "…" menu).
    public var canDeleteCurrentConversation: Bool {
        historyStore != nil && (conversation != nil || viewed != nil)
    }

    /// Deletes the conversation that is open or shown; the panel starts a new one.
    public func deleteCurrentConversation() {
        guard let id = conversation?.id ?? viewed?.id else { return }
        deleteConversation(id)
    }
}
