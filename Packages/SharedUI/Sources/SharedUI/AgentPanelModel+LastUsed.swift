import AgentKit
import Foundation

// What the panel remembers for a vault between two runs (docs/08, "Start panelu"): the agent that was used last and
// the conversation that was open, so that the panel opens with them. Only ids are kept (no text), in a small file in
// the folder of the history, which is outside the vault. The conversation itself is opened by `openConversation`, so
// it follows the same rules as one opened from the history by hand.

/// The file `last-used.state` of the history folder.
struct LastUsedState: Codable, Equatable, Sendable {
    var agent: StoredAgent
    var conversation: UUID?

    static let fileName = "last-used.state"
    static let maximumBytes = 16 * 1_024
}

extension AgentPanelModel {
    /// Whether anything is set up that the panel can talk to: a provider of the direct API with a key (or one that
    /// needs none), or an ACP agent. Without any, the panel asks to set one up instead of asking for the key of a
    /// provider the person never chose.
    public var hasConfiguredAgent: Bool {
        !providerChoices.isEmpty || !acpChoices.isEmpty || !remoteChoices.isEmpty
    }

    /// Opens the panel as it was left: with the agent used last and its last conversation, when something is set up.
    /// Nothing is sent and no agent is started (the connection is made with the first message). Returns whether the
    /// panel was opened on an agent; the caller shows the tab of the agent then.
    @discardableResult
    public func restoreLastUsed() async -> Bool {
        guard !isShutDown, hasConfiguredAgent else { return false }
        // The person was faster than the start: what they began stays.
        guard entries.isEmpty, conversation == nil, viewed == nil else { return false }
        let last = await readLastUsed()
        // The person was faster while the file was read.
        guard !isShutDown, entries.isEmpty, conversation == nil, viewed == nil else { return false }
        isRestoringLastUsed = true
        defer { isRestoringLastUsed = false }
        // A vault that has none yet takes the default agent an older version stored, once (#1038).
        let legacy = legacyDefaultAgent
        let agent = last?.agent ?? legacy
        chooseAgent(agent)
        if last == nil, let legacy, backend == .acp(legacy.acpID ?? ""), isUsable(backend, provider: provider) {
            // Only when that very agent is the one the panel holds now (a disabled one is not taken: the person chooses).
            adoptLegacyDefaultAgent()
        } else if last != nil, effective.legacyDefaultAgentID != nil {
            // The agent used last wins; the old default is not needed any more.
            settings.updateSettings(for: vault.id) { $0.legacyDefaultAgentID = nil }
        }
        guard let id = last?.conversation else { return true }
        switch openConversation(id) {
        case .opened where recipientGone || viewingOnly || !isUsable(backend, provider: provider):
            // The agent of that conversation is gone, switched off or without a key, or the folders changed since: the
            // panel starts empty with an agent that can be used, and the conversation stays in the history.
            resetConversation(notice: nil)
            chooseAgent(agent)
        case .opened:
            isRestoringLastUsed = false
            rememberLastUsed()
        case .needsUnlock, .unavailable:
            // The file keeps pointing to it: it opens at the next start, when the notes are unlocked.
            break
        }
        return true
    }

    // MARK: Writing

    /// Writes the agent the panel took from the legacy default as the agent used last and drops the legacy value, so
    /// it is used once.
    private func adoptLegacyDefaultAgent() {
        rememberLastUsed(force: true)
        settings.updateSettings(for: vault.id) { $0.legacyDefaultAgentID = nil }
    }

    /// Keeps the agent (and the open conversation) for the next start of the vault.
    func rememberLastUsed(force: Bool = false) {
        guard let store = historyStore, !isShutDown, !recipientGone, force || !isRestoringLastUsed else { return }
        let state = LastUsedState(agent: storedAgent, conversation: conversation?.id)
        guard let data = try? JSONEncoder().encode(state) else { return }
        let directory = store.directory
        historyQueue.async {
            let url = directory.appendingPathComponent(LastUsedState.fileName)
            try? AgentHistoryStore.atomicWrite(data, to: url, in: directory)
        }
    }

    // MARK: Reading

    private func readLastUsed() async -> LastUsedState? {
        guard let directory = historyStore?.directory else { return nil }
        return await onHistoryQueue {
            let url = directory.appendingPathComponent(LastUsedState.fileName)
            guard let data = try? Data(contentsOf: url), data.count <= LastUsedState.maximumBytes else { return nil }
            return try? JSONDecoder().decode(LastUsedState.self, from: data)
        }
    }

    // MARK: Choosing

    /// The default agent of an older version of the settings, as the agent used last (only an ACP agent that is set up).
    private var legacyDefaultAgent: StoredAgent? {
        guard let id = effective.legacyDefaultAgentID, effective.acpAgents.contains(where: { $0.id == id }) else {
            return nil
        }
        return StoredAgent(
            backend: "acp", provider: nil, acpID: id, name: effective.acpAgents.first { $0.id == id }?.name ?? id)
    }

    /// Switches to the agent used last when it can still be used, otherwise to one that can (the one used last may be an
    /// agent that is not set up while another one is).
    private func chooseAgent(_ stored: StoredAgent?) {
        if let stored, let target = usableTarget(of: stored) {
            select(target)
        } else if !isUsable(backend, provider: provider) {
            // A fallback is no choice of the person: the panel takes the only agent, and among
            // more agents it waits for the person to choose one (#902).
            agentPicked = false
            alignIdleAgent()
        }
    }

    private enum Target {
        case provider(ProviderChoice)
        case backend(AgentBackend)
    }

    private func select(_ target: Target) {
        switch target {
        case .provider(let choice): selectProvider(choice)
        case .backend(let backend): selectBackend(backend)
        }
    }

    private func usableTarget(of stored: StoredAgent) -> Target? {
        switch stored.backend {
        case "acp":
            guard let id = stored.acpID.map(restoredACPID), acpChoices.contains(.acp(id)) else { return nil }
            return .backend(.acp(id))
        case "remote":
            guard let id = stored.acpID, remoteChoices.contains(.remote(id)) else { return nil }
            return .backend(.remote(id))
        default:
            guard let choice = stored.provider.flatMap({ ProviderChoice(rawValue: $0) }),
                providerChoices.contains(choice)
            else { return nil }
            return .provider(choice)
        }
    }

    func isUsable(_ backend: AgentBackend, provider: ProviderChoice) -> Bool {
        switch backend {
        case .api: providerChoices.contains(provider)
        case .acp, .remote: choices.contains(backend)
        }
    }
}
