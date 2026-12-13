import AgentKit
import Foundation

/// What an agent may do with the notes (docs/08, docs/09 "Úroveň oprávnění"). A change applies at once. The default is
/// "Drafts", the strictest level that lets the agent change anything.
public enum AgentPermissionLevel: String, Sendable, Codable, CaseIterable {
    /// The agent reads and searches notes; it changes nothing. An ACP agent is asked for a mode that does not write, and
    /// every request of its own tools to write is refused.
    case read
    /// The agent reads, and its changes are drafts: proposals that only the person applies, one by one. An ACP agent's own
    /// tools that write (a shell, an editor of files) are refused, so it has to go through the proposals.
    case drafts
    /// Like "Drafts", and the person may also allow an ACP agent to write with its own tools: its request shows a card, and
    /// whatever the agent then changes is shown as a diff that can be undone. Note62 never writes without the person
    /// either approving a proposal or answering such a card.
    case write

    /// The default for new settings and for settings that say nothing (or something unknown).
    public static let standard = AgentPermissionLevel.drafts

    /// Whether a tool that proposes a change to a note may be offered to the agent.
    public var allowsProposals: Bool { self != .read }

    /// The file editing tools of the agent that are not offered to it below the level of writing (the adapter of Claude
    /// Code reads them from the session; other agents ignore them). The refusal of their permission requests stays.
    var disallowedAgentTools: [String] {
        self == .write ? [] : ["Edit", "MultiEdit", "Write", "NotebookEdit"]
    }

    /// What an ACP agent is asked of its mode (docs/08).
    var modeIntent: ACPModeIntent { self == .read ? .readOnly : .askBeforeChange }
}

/// The basic instructions of the agent: the system prompt it gets from a new conversation on (docs/08).
public enum AgentInstructions {
    /// The most characters the person may write; a longer text is cut.
    public static let characterLimit = 4_000

    /// The text used when the person wrote none: what Note62 is, how the agent works with notes, and the style.
    public static let defaultText = """
        You are the assistant of Note62, a note-taking app. The notes are Markdown files in a folder (the vault). \
        Tasks are list items such as `- [ ] Call the plumber @2026-12-24`; notes link to each other with \
        `[[Note name]]` and carry tags such as `#garden`.

        Use the tools to read, search and list notes before you answer a question about them, and say which notes \
        you used. Propose a change to a note only when asked; the person confirms every change, so never claim that \
        something was changed before it was applied.

        Answer in the language the person writes in, briefly and to the point. Do not state anything you did not \
        verify in the notes as certain: say that you are not sure instead.
        """

    /// The text of the settings as it is stored: empty text (or the default itself) means the default, a longer text
    /// than the limit is cut, white space at the ends goes.
    public static func stored(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != defaultText else { return nil }
        return String(trimmed.prefix(characterLimit))
    }

    /// The instructions a conversation starts with: the person's text, or the default one.
    public static func effective(_ settings: AgentSettings) -> String { settings.instructions ?? defaultText }
}

/// The keys that name an agent of the panel in the settings (`AgentSettings.disabledAgents`).
public enum AgentChoiceKey {
    /// An ACP agent of the settings.
    public static func acp(_ id: String) -> String { "acp:\(id)" }
    /// A provider of the direct API.
    public static func api(_ choice: ProviderChoice) -> String { "api:\(choice.rawValue)" }
    /// The model of the device.
    public static let device = "device"
}

extension AgentSettings {
    /// Whether the agent is on in the panel (every agent is, until the person switches it off).
    public func isAgentEnabled(_ key: String) -> Bool { !disabledAgents.contains(key) }
}

/// The settings of the agents are kept per device (not in the vault, so they are not synchronized): the global ones
/// and, for a vault that asked for them, settings of its own (docs/09, "Nastavení > Agent"). A vault without its own
/// settings uses the global ones.
extension AgentSettingsModel {
    /// The settings that apply to a vault: its own when it has them, otherwise the global ones.
    public func settings(for vault: UUID?) -> AgentSettings {
        guard let vault, let own = override(for: vault) else { return settings }
        return own
    }

    /// The settings a vault has of its own, `nil` when it uses the global ones.
    public func override(for vault: UUID) -> AgentSettings? {
        // The cache is not observed; the revision is, so a view that reads the settings of a vault is redrawn when
        // they change.
        _ = overrideRevision
        if let cached = overrideCache[vault] { return cached }
        let loaded = store.loadOverride(for: vault)
        overrideCache[vault] = .some(loaded)
        return loaded
    }

    /// Whether the vault has settings of its own ("Pro tento vault: Vlastní").
    public func usesOwnSettings(_ vault: UUID) -> Bool { override(for: vault) != nil }

    /// Switches a vault to settings of its own (they start as a copy of the global ones) or back to the global ones
    /// (the settings of its own are dropped).
    public func setUsesOwnSettings(_ own: Bool, for vault: UUID) {
        guard own != usesOwnSettings(vault) else { return }
        if own {
            store.saveOverride(settings, for: vault)
            overrideCache[vault] = .some(settings)
        } else {
            // The remote agents of the vault go with its settings, and so do their tokens (no scope uses them).
            let gone = override(for: vault)?.remoteAgents.map(\.id) ?? []
            let scope = remoteScope(for: vault)
            store.removeOverride(for: vault)
            overrideCache[vault] = .some(nil)
            if !gone.isEmpty { purgeRemoteTokens(agents: gone, scope: scope) }
        }
        overrideRevision += 1
    }

    /// Changes the settings that apply to a vault: its own when it has them, otherwise the global ones.
    public func updateSettings(for vault: UUID?, _ change: (inout AgentSettings) -> Void) {
        guard let vault, var own = override(for: vault) else { return update(change) }
        let before = own
        change(&own)
        guard own != before else { return }
        store.saveOverride(own, for: vault)
        overrideCache[vault] = .some(own)
        overrideRevision += 1
    }

    // MARK: Instructions, permission and the agents of the panel

    /// Sets the basic instructions (`nil`, empty text or the default text bring the default back).
    public func setInstructions(_ text: String?, for vault: UUID? = nil) {
        let stored = text.flatMap { AgentInstructions.stored($0) }
        updateSettings(for: vault) { $0.instructions = stored }
    }

    public func setPermission(_ level: AgentPermissionLevel, for vault: UUID? = nil) {
        updateSettings(for: vault) { $0.permission = level }
    }

    /// After how many days the saved conversations are deleted (`0`: never).
    public func setHistoryRetention(days: Int, for vault: UUID? = nil) {
        updateSettings(for: vault) { $0.historyRetentionDays = max(0, days) }
    }

    /// Switches an agent on or off for the panel (`AgentChoiceKey`).
    public func setAgent(_ key: String, enabled: Bool, for vault: UUID? = nil) {
        updateSettings(for: vault) { settings in
            settings.disabledAgents.removeAll { $0 == key }
            if !enabled { settings.disabledAgents.append(key) }
        }
    }

    // MARK: Provider of the vault

    /// The model of a provider in the settings that apply to a vault.
    public func model(for kind: ProviderKind, vault: UUID?) -> String {
        let current = settings(for: vault)
        if kind == .anthropic { return current.model }
        let stored = current.providerModels[ProviderChoice(kind).rawValue]
        return stored.flatMap { $0.isEmpty ? nil : $0 } ?? kind.defaultModel
    }

    /// Sets the model of a provider in the settings that apply to a vault; an empty ID brings the default back.
    public func setModel(_ id: String, for kind: ProviderKind, vault: UUID?) {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        updateSettings(for: vault) {
            if kind == .anthropic {
                $0.model = trimmed.isEmpty ? ClaudeConfiguration.defaultModel : trimmed
            } else {
                $0.providerModels[ProviderChoice(kind).rawValue] = trimmed.isEmpty ? nil : trimmed
            }
        }
    }

    /// The address of Ollama in the settings that apply to a vault.
    public func ollamaURL(vault: UUID?) -> URL { settings(for: vault).ollamaURL ?? ProviderKind.ollama.defaultBaseURL }

    /// Sets the address of Ollama in the settings that apply to a vault (see `setOllamaURL(_:)`).
    @discardableResult
    public func setOllamaURL(_ text: String, vault: UUID?) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            updateSettings(for: vault) { $0.ollamaURL = nil }
            return true
        }
        guard let url = URL(string: trimmed), ProviderCatalog.isValidOllamaEndpoint(url) else { return false }
        updateSettings(for: vault) { $0.ollamaURL = url == ProviderKind.ollama.defaultBaseURL ? nil : url }
        return true
    }

    /// Writes the address that a field shows, but only when it was edited and the scope is still the one the field
    /// was loaded for. A field that goes away after Default / Custom was switched would otherwise write its text
    /// (or an empty one) into the settings of the other scope. Returns nil when nothing was written, else the result
    /// of `setOllamaURL(_:vault:)`.
    @discardableResult
    public func commitOllamaURL(
        _ text: String, loadedText: String, loadedOwnSettings: Bool, vault: UUID?
    ) -> Bool? {
        let ownNow = vault.map { usesOwnSettings($0) } ?? false
        guard text != loadedText, ownNow == loadedOwnSettings else { return nil }
        return setOllamaURL(text, vault: vault)
    }
}
