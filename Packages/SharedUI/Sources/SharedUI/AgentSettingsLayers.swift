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

/// The settings of the agents are kept per device (not in the vault, so they are not synchronized) and every vault has
/// settings of its own (docs/09, "Nastavení > Agent"). The global settings (`settings`) are what the app kept before
/// that: the source of the copy a vault that existed then gets (`migrateLegacySettings(vaults:)`).
extension AgentSettingsModel {
    /// What a vault without settings of its own has: the global settings until the vaults that existed are converted,
    /// then an empty start (`AgentSettings.forNewVault`).
    var baseline: AgentSettings { legacyMigrated ? .forNewVault : settings }

    /// The settings that apply to a vault (the global ones without a vault).
    public func settings(for vault: UUID?) -> AgentSettings {
        guard let vault else { return settings }
        return override(for: vault) ?? baseline
    }

    /// The settings a vault has of its own, `nil` while it has none yet (it then shows `baseline`).
    public func override(for vault: UUID) -> AgentSettings? {
        // The cache is not observed; the revision is, so a view that reads the settings of a vault is redrawn when
        // they change.
        _ = overrideRevision
        if let cached = overrideCache[vault] { return cached }
        let loaded = store.loadOverride(for: vault)
        overrideCache[vault] = .some(loaded)
        return loaded
    }

    /// Whether the vault has settings of its own stored.
    public func usesOwnSettings(_ vault: UUID) -> Bool { override(for: vault) != nil }

    /// Gives a vault its settings when it has none: a copy of the global ones for a vault that existed before this
    /// version, an empty start for a new vault. Any change of the settings of a vault does this first.
    public func ensureOwnSettings(for vault: UUID) {
        guard !usesOwnSettings(vault) else { return }
        adopt(baseline, for: vault)
    }

    /// Converts the vaults that exist (once): each gets a copy of the global settings, and the remote tokens go with
    /// it. A vault that appears later starts empty.
    public func migrateLegacySettings(vaults: [UUID]) {
        guard !legacyMigrated else { return }
        for vault in vaults where !usesOwnSettings(vault) { adopt(settings, for: vault) }
        store.markLegacyVaultsMigrated()
        legacyMigrated = true
        overrideRevision += 1
    }

    private func adopt(_ start: AgentSettings, for vault: UUID) {
        store.saveOverride(start, for: vault)
        overrideCache[vault] = .some(start)
        overrideRevision += 1
        // The tokens of the remote agents live under the scope of the settings: the copy needs its own.
        // The work is stored first and finished from there (`copyRemoteTokens`), so it is not lost with the process.
        if !start.remoteAgents.isEmpty {
            store.setPendingTokenCopies(start.remoteAgents.map(\.id), for: vault)
            copyRemoteTokens(to: vault)
        }
    }

    /// Changes the settings that apply to a vault (the global ones without a vault).
    public func updateSettings(for vault: UUID?, _ change: (inout AgentSettings) -> Void) {
        guard let vault else { return update(change) }
        ensureOwnSettings(for: vault)
        guard var own = override(for: vault) else { return }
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

    /// Writes the address that a field shows, but only when it was edited. Returns nil when nothing was written, else
    /// the result of `setOllamaURL(_:vault:)`.
    @discardableResult
    public func commitOllamaURL(_ text: String, loadedText: String, vault: UUID?) -> Bool? {
        guard text != loadedText else { return nil }
        return setOllamaURL(text, vault: vault)
    }
}
