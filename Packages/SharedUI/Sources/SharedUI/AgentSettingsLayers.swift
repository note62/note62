import AgentKit
import Foundation

/// The keys that name an agent of the panel in the settings (`AgentSettings.disabledAgents`).
public enum AgentChoiceKey {
    /// An ACP agent of the settings.
    public static func acp(_ id: String) -> String { "acp:\(id)" }
    /// A provider of the direct API.
    public static func api(_ choice: ProviderChoice) -> String { "api:\(choice.rawValue)" }
}

extension AgentSettings {
    /// Whether the agent is on in the panel (every agent is, until the person switches it off). Ollama of older
    /// settings that was never set up is off (`LegacyImplicitOllama`).
    public func isAgentEnabled(_ key: String) -> Bool {
        if disabledAgents.contains(key) { return false }
        return key != AgentChoiceKey.api(.ollama) || !LegacyImplicitOllama.isImplicitlyOn(self)
    }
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

    // MARK: The agents of the panel

    /// After how many days the saved conversations are deleted (`0`: never).
    public func setHistoryRetention(days: Int, for vault: UUID? = nil) {
        updateSettings(for: vault) { $0.historyRetentionDays = max(0, days) }
    }

    /// Whether agents may change the vault through the MCP server of the app.
    public func setMCPWrites(_ allowed: Bool, for vault: UUID? = nil) {
        updateSettings(for: vault) { $0.allowsMCPWrites = allowed }
    }

    /// Sets the folder for the notes of the agent (a saved conversation); `nil` or an empty text brings back the
    /// default one.
    /// - Returns: `false` when the path is not a folder of the vault (nothing is changed).
    @discardableResult
    public func setOutputFolder(_ folder: String?, for vault: UUID? = nil) -> Bool {
        guard let folder, !folder.trimmingCharacters(in: .whitespaces).isEmpty else {
            updateSettings(for: vault) { $0.outputFolder = nil }
            return true
        }
        guard let normalized = AgentSettingsModel.normalizedFolder(folder) else { return false }
        updateSettings(for: vault) { $0.outputFolder = normalized }
        return true
    }

    /// Switches an agent on or off for the panel (`AgentChoiceKey`).
    public func setAgent(_ key: String, enabled: Bool, for vault: UUID? = nil) {
        updateSettings(for: vault) { settings in
            // The switch of Ollama is made explicit first, so that it means the same after the change.
            LegacyImplicitOllama.migrate(&settings)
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
