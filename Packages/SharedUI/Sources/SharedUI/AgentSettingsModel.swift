import AgentKit
import Foundation
import Observation
import VaultKit

/// What the user chose about the agent (docs/09, "Nastavení > Agent"). The API key is not here: it lives only in
/// the `SecretStore` (the Keychain), never in a file, a default or a log.
public struct AgentSettings: Sendable, Codable, Equatable {
    /// The model ID used for the API (docs/08: the newest Sonnet by default).
    public var model = ClaudeConfiguration.defaultModel
    /// Vault-relative folders the agent never sees (docs/08, "Soukromí").
    public var excludedFolders: [String] = []
    /// The ACP agents the user set up (docs/08, "Spuštění"). Their secret variables are not here, see `ACPAgentSetting`.
    public var acpAgents: [ACPAgentSetting] = []
    /// The remote ACP agents (a server with an agent, `RemoteACPAgentSetting`). The tokens are in the secret store.
    public var remoteAgents: [RemoteACPAgentSetting] = []
    /// The default agent an older version stored (`defaultAgentID`, removed in #1038). Kept under its old key until the panel
    /// has used it once as the agent used last (when the vault has none yet), then cleared (`AgentPanelModel.restoreLastUsed`).
    var legacyDefaultAgentID: String?
    /// The provider of the direct API a new conversation starts with (docs/08, "Poskytovatelé").
    public var provider = ProviderChoice.anthropic
    /// The models of the providers other than Claude (the Claude model is `model`), by `ProviderChoice.rawValue`.
    public var providerModels: [String: String] = [:]
    /// The effort (how much the model thinks) per provider, by `ProviderChoice.rawValue` and `AgentEffort.rawValue`.
    public var providerEfforts: [String: String] = [:]
    /// What was chosen for an ACP agent (the model, the effort): its ID, then the ID of the option and the value.
    public var acpChoices: [String: [String: String]] = [:]
    /// The last options (the model, the effort) an ACP agent announced, by its ID: the panel offers them while no
    /// session runs (another conversation, a restart). A session that announces its options replaces them.
    public var acpOffers: [String: [ACPConfigOption]] = [:]
    /// The address of Ollama; `nil` is the default one. Only a loopback address is stored.
    public var ollamaURL: URL?
    /// Agents the person switched off for the panel, by `AgentChoiceKey` (`acp:<id>`, `api:<provider>`).
    public var disabledAgents: [String] = []
    /// After how many days a saved conversation is deleted (docs/08, "Historie konverzací"); `0` keeps them for ever.
    public var historyRetentionDays = AgentSettings.defaultRetentionDays
    /// The vault folder where the notes of the agent go (a saved conversation, docs/08); `nil` is the default one
    /// (`Agent` in the Inbox folder, `VaultSession.defaultAgentOutputFolder`).
    public var outputFolder: String?
    /// Whether agents may change the vault through the MCP server of the app (docs/08). On by default; off leaves
    /// the server read-only.
    public var allowsMCPWrites = true
    /// Whether the switch of Ollama says what the person chose (#1040). Settings of an older version had every provider
    /// on until switched off, so Ollama counted as on although it was never set up; such settings read it as off
    /// (`LegacyImplicitOllama`). It is `true` once the switch is explicit.
    var implicitOllamaResolved = false

    public static let defaultRetentionDays = 90

    /// What a vault starts with (docs/09): no agent, no provider (every provider is off in
    /// the panel), API keys are kept for the whole device, so they are not part of it.
    public static var forNewVault: AgentSettings {
        var settings = AgentSettings()
        settings.disabledAgents = ProviderChoice.allCases.map { AgentChoiceKey.api($0) }
        settings.implicitOllamaResolved = true
        return settings
    }
    /// What the settings offer (`0`: never).
    public static let retentionChoices = [7, 30, 90, 365, 0]

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case model, excludedFolders, acpAgents, remoteAgents, provider, providerModels, providerEfforts, acpChoices
        case acpOffers, ollamaURL, disabledAgents, historyRetentionDays, outputFolder, allowsMCPWrites
        case implicitOllamaResolved
        case legacyDefaultAgentID = "defaultAgentID"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AgentSettings()
        model = (try? container.decodeIfPresent(String.self, forKey: .model)) ?? defaults.model
        excludedFolders = (try? container.decodeIfPresent([String].self, forKey: .excludedFolders)) ?? []
        acpAgents = (try? container.decodeIfPresent([ACPAgentSetting].self, forKey: .acpAgents)) ?? []
        remoteAgents = (try? container.decodeIfPresent([RemoteACPAgentSetting].self, forKey: .remoteAgents)) ?? []
        legacyDefaultAgentID = (try? container.decodeIfPresent(String.self, forKey: .legacyDefaultAgentID)) ?? nil
        // A stored `apple` (the model of the device, removed in #823) does not decode, so the default provider applies.
        provider = (try? container.decodeIfPresent(ProviderChoice.self, forKey: .provider)) ?? defaults.provider
        providerModels =
            ((try? container.decodeIfPresent([String: String].self, forKey: .providerModels)) ?? [:])
            .filter { $0.key != "apple" }
        providerEfforts =
            ((try? container.decodeIfPresent([String: String].self, forKey: .providerEfforts)) ?? [:])
            .filter { $0.key != "apple" }
        acpChoices =
            (try? container.decodeIfPresent([String: [String: String]].self, forKey: .acpChoices)) ?? [:]
        acpOffers =
            (try? container.decodeIfPresent([String: [ACPConfigOption]].self, forKey: .acpOffers)) ?? [:]
        ollamaURL = (try? container.decodeIfPresent(URL.self, forKey: .ollamaURL))
            .flatMap { ProviderCatalog.isValidOllamaEndpoint($0) ? $0 : nil }
        // The basic instructions an older version stored (`instructions`) are not read: the rules of the agent live in
        // `AGENTS.md` of the vault (#752). Settings of an older version have none of the other keys: the defaults apply.
        // The model of the device (`device`, `api:apple`) is gone (#823): what the settings keep of it is dropped.
        disabledAgents =
            ((try? container.decodeIfPresent([String].self, forKey: .disabledAgents)) ?? [])
            .filter { $0 != "device" && $0 != "api:apple" }
        historyRetentionDays =
            ((try? container.decodeIfPresent(Int.self, forKey: .historyRetentionDays)) ?? nil)
            .flatMap { $0 >= 0 ? $0 : nil } ?? AgentSettings.defaultRetentionDays
        // Kept as it is stored: a folder that is not valid (edited by hand) is reported when a conversation is saved.
        outputFolder = ((try? container.decodeIfPresent(String.self, forKey: .outputFolder)) ?? nil)
            .flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        allowsMCPWrites = ((try? container.decodeIfPresent(Bool.self, forKey: .allowsMCPWrites)) ?? nil) ?? true
        implicitOllamaResolved =
            ((try? container.decodeIfPresent(Bool.self, forKey: .implicitOllamaResolved)) ?? nil) ?? false
        LegacyGeminiPreset.migrate(&self)
        LegacyPresetNames.migrate(&self)
        LegacyPresetCopies.migrate(&self)
    }
}

/// Where the settings live.
public protocol AgentSettingsStore: Sendable {
    /// The global settings of this device.
    func load() -> AgentSettings
    func save(_ settings: AgentSettings)
    /// The settings a vault has of its own (docs/09): `nil` when it uses the global ones. They stay on this device
    /// (they are not in the vault, so they are not synchronized).
    func loadOverride(for vault: UUID) -> AgentSettings?
    func saveOverride(_ settings: AgentSettings, for vault: UUID)
    func removeOverride(for vault: UUID)
    /// The vaults that have settings of their own.
    func overrideVaults() -> [UUID]
    /// Whether the vaults that existed before every vault got settings of its own were given their copy of the
    /// global settings (`AgentSettingsModel.migrateLegacySettings(vaults:)`).
    func legacyVaultsMigrated() -> Bool
    func markLegacyVaultsMigrated()
    /// The remote agents of a vault whose tokens still have to be copied into the scope of the vault. The work is
    /// stored, so that it is finished after a restart or a failure of the Keychain; an agent leaves the list only once
    /// its token is there (or there was nothing to copy).
    func pendingTokenCopies(for vault: UUID) -> [String]
    func setPendingTokenCopies(_ agents: [String], for vault: UUID)
    /// The vaults that have tokens to copy.
    func vaultsWithPendingTokenCopies() -> [UUID]
}

extension AgentSettingsStore {
    public func loadOverride(for vault: UUID) -> AgentSettings? { nil }
    public func saveOverride(_ settings: AgentSettings, for vault: UUID) {}
    public func removeOverride(for vault: UUID) {}
    public func overrideVaults() -> [UUID] { [] }
    public func legacyVaultsMigrated() -> Bool { false }
    public func markLegacyVaultsMigrated() {}
    public func pendingTokenCopies(for vault: UUID) -> [String] { [] }
    public func setPendingTokenCopies(_ agents: [String], for vault: UUID) {}
    public func vaultsWithPendingTokenCopies() -> [UUID] { [] }
}

/// Settings in `UserDefaults` as one JSON value.
public struct UserDefaultsAgentSettingsStore: AgentSettingsStore, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "agentSettings") {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> AgentSettings {
        guard let data = defaults.data(forKey: key),
            let settings = try? JSONDecoder().decode(AgentSettings.self, from: data)
        else { return AgentSettings() }
        return settings
    }

    public func save(_ settings: AgentSettings) {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: key) }
        NotificationCenter.default.post(name: .excludedFoldersSaved, object: nil)
    }

    private var migratedKey: String { "\(key).vaultsMigrated" }

    public func legacyVaultsMigrated() -> Bool { defaults.bool(forKey: migratedKey) }
    public func markLegacyVaultsMigrated() { defaults.set(true, forKey: migratedKey) }

    private var pendingPrefix: String { "\(key).tokenCopy." }

    public func pendingTokenCopies(for vault: UUID) -> [String] {
        defaults.stringArray(forKey: pendingPrefix + vault.uuidString.lowercased()) ?? []
    }

    public func setPendingTokenCopies(_ agents: [String], for vault: UUID) {
        let name = pendingPrefix + vault.uuidString.lowercased()
        if agents.isEmpty { defaults.removeObject(forKey: name) } else { defaults.set(agents, forKey: name) }
    }

    public func vaultsWithPendingTokenCopies() -> [UUID] {
        defaults.dictionaryRepresentation().keys.compactMap { name in
            name.hasPrefix(pendingPrefix) ? UUID(uuidString: String(name.dropFirst(pendingPrefix.count))) : nil
        }
    }

    private func overrideKey(_ vault: UUID) -> String { "\(key).vault.\(vault.uuidString.lowercased())" }

    public func loadOverride(for vault: UUID) -> AgentSettings? {
        defaults.data(forKey: overrideKey(vault)).flatMap { try? JSONDecoder().decode(AgentSettings.self, from: $0) }
    }

    public func saveOverride(_ settings: AgentSettings, for vault: UUID) {
        if let data = try? JSONEncoder().encode(settings) { defaults.set(data, forKey: overrideKey(vault)) }
        NotificationCenter.default.post(name: .excludedFoldersSaved, object: nil)
    }

    public func removeOverride(for vault: UUID) { defaults.removeObject(forKey: overrideKey(vault)) }

    public func overrideVaults() -> [UUID] {
        let prefix = "\(key).vault."
        return defaults.dictionaryRepresentation().keys.compactMap { name in
            name.hasPrefix(prefix) ? UUID(uuidString: String(name.dropFirst(prefix.count))) : nil
        }
    }
}

/// Settings kept in memory (tests, previews).
public final class MemoryAgentSettingsStore: AgentSettingsStore, @unchecked Sendable {
    private let lock = NSLock()
    private var settings: AgentSettings
    private var overrides: [UUID: AgentSettings] = [:]
    private var migrated = false
    private var pendingCopies: [UUID: [String]] = [:]

    public init(_ settings: AgentSettings = AgentSettings()) { self.settings = settings }

    public func load() -> AgentSettings { lock.withLock { settings } }
    public func save(_ settings: AgentSettings) { lock.withLock { self.settings = settings } }
    public func loadOverride(for vault: UUID) -> AgentSettings? { lock.withLock { overrides[vault] } }
    public func saveOverride(_ settings: AgentSettings, for vault: UUID) {
        lock.withLock { overrides[vault] = settings }
    }
    public func removeOverride(for vault: UUID) { lock.withLock { overrides[vault] = nil } }
    public func overrideVaults() -> [UUID] { lock.withLock { Array(overrides.keys) } }
    public func legacyVaultsMigrated() -> Bool { lock.withLock { migrated } }
    public func markLegacyVaultsMigrated() { lock.withLock { migrated = true } }
    public func pendingTokenCopies(for vault: UUID) -> [String] { lock.withLock { pendingCopies[vault] ?? [] } }
    public func setPendingTokenCopies(_ agents: [String], for vault: UUID) {
        lock.withLock { pendingCopies[vault] = agents.isEmpty ? nil : agents }
    }
    public func vaultsWithPendingTokenCopies() -> [UUID] { lock.withLock { Array(pendingCopies.keys) } }
}

/// Whether an API key is stored.
public enum APIKeyState: Equatable, Sendable {
    /// Not asked yet.
    case unknown
    case missing
    case stored
    /// The secret store failed (the Keychain is not available to an unsigned build, for example).
    case unavailable(String)
}

/// The model behind the Agent settings and the key of the panel: the model, the excluded folders and the API key.
/// The key goes to the `SecretStore` and is not kept: the model only knows whether there is one.
@MainActor
@Observable
public final class AgentSettingsModel {
    public private(set) var settings: AgentSettings
    /// The state of the key of every provider that has one, by provider.
    public internal(set) var keyStates: [ProviderKind: APIKeyState] = [:]
    /// The state of the Claude key.
    public internal(set) var keyState: APIKeyState {
        get { keyStates[.anthropic] ?? .unknown }
        set { keyStates[.anthropic] = newValue }
    }
    /// Accounts of the secret variables of ACP agents that have a stored value.
    public internal(set) var acpSecretsStored: Set<String> = []
    /// Accounts of the tokens of remote ACP agents that have a stored value.
    public internal(set) var remoteTokensStored: Set<String> = []
    /// The last failure to store or delete a token of a remote agent (the Keychain said no), for the settings to show.
    public internal(set) var remoteTokenError: String?
    /// Grows when the settings of a vault were set or removed, so that views that show them are redrawn.
    public internal(set) var overrideRevision = 0
    /// Whether the vaults that existed before every vault got settings of its own have their copy of the global
    /// settings. From then on a vault without settings of its own starts empty (`AgentSettings.forNewVault`).
    public internal(set) var legacyMigrated: Bool
    /// The cleaning of tokens of a scope that was given up; token operations wait for it.
    @ObservationIgnored var pendingTokenWork: Task<Void, Never>?
    /// Token operations run one at a time (`withTokenLock`), so that a read and the write that depends on it
    /// cannot be interleaved with another write.
    @ObservationIgnored var tokenLockHeld = false
    /// Numbers the readings of the stored tokens (`refreshRemoteTokens`); only the newest one is kept.
    @ObservationIgnored var remoteRefreshGeneration = 0
    @ObservationIgnored var tokenLockWaiters: [CheckedContinuation<Void, Never>] = []
    /// The network the panel connects to remote agents with (tests replace it with a fake one).
    @ObservationIgnored public var remoteEnvironment = RemoteLinkEnvironment.live
    /// Whether a connection to a remote agent is encrypted with the vault key (the apps set their own).
    @ObservationIgnored public var remoteSecurity: RemoteAgentSecurityProvider = RemoteAgentSecurity.plain
    @ObservationIgnored public let secrets: any SecretStore
    @ObservationIgnored let store: any AgentSettingsStore
    /// The settings of the vaults read so far (`nil`: the vault has none).
    @ObservationIgnored var overrideCache: [UUID: AgentSettings?] = [:]
    @ObservationIgnored private let account: String
    /// The vaults whose excluded folders a rename or a move is rewriting now.
    @ObservationIgnored var movingExclusions: Set<UUID> = []
    @ObservationIgnored private var exclusionObservers: NotificationTokens?

    /// The models the settings offer (any other ID can be typed).
    public static let knownModels = ClaudeConfiguration.knownModels

    public init(
        store: any AgentSettingsStore, secrets: any SecretStore, account: String = ClaudeConfiguration().apiKeyAccount
    ) {
        self.store = store
        self.secrets = secrets
        self.account = account
        settings = store.load()
        legacyMigrated = store.legacyVaultsMigrated()
        exclusionObservers = observeExclusionMoves()
    }

    /// A readable name of a model ID: `claude-sonnet-5-5` is "Claude Sonnet 5.5". An ID of another shape is
    /// returned as it is.
    public static func displayName(ofModel id: String) -> String {
        let parts = id.split(separator: "-").map(String.init)
        guard parts.count >= 3, parts[0] == "claude", let family = parts[1].first, parts[1].allSatisfy(\.isLetter),
            parts[2...].allSatisfy({ (1...3).contains($0.count) && $0.allSatisfy(\.isNumber) })
        else { return id }
        return "Claude \(family.uppercased())\(parts[1].dropFirst()) \(parts[2...].joined(separator: "."))"
    }

    /// The account name of the Claude key in the secret store.
    public var keyAccount: String { account }

    /// The account name of the key of a provider.
    public func keyAccount(for kind: ProviderKind) -> String { kind == .anthropic ? account : kind.apiKeyAccount }

    /// The state of the key of a provider (`.unknown` until it is asked for).
    public func keyState(for kind: ProviderKind) -> APIKeyState { keyStates[kind] ?? .unknown }

    // MARK: Key

    /// Looks the key of a provider up (the value is dropped at once).
    public func refreshKey(for kind: ProviderKind = .anthropic) async {
        do {
            keyStates[kind] = try await secrets.secret(for: keyAccount(for: kind)) == nil ? .missing : .stored
        } catch {
            keyStates[kind] = .unavailable(Self.describe(error))
        }
    }

    /// Looks the keys of all providers up.
    public func refreshAllKeys() async {
        for kind in ProviderKind.allCases { await refreshKey(for: kind) }
    }

    /// Stores the key. Leading and trailing white space (a pasted newline) is dropped; an empty value changes
    /// nothing. Returns whether the key was stored.
    @discardableResult
    public func saveKey(_ key: String, for kind: ProviderKind = .anthropic) async -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        do {
            try await secrets.setSecret(trimmed, for: keyAccount(for: kind))
            keyStates[kind] = .stored
            return true
        } catch {
            keyStates[kind] = .unavailable(Self.describe(error))
            return false
        }
    }

    public func removeKey(for kind: ProviderKind = .anthropic) async {
        do {
            try await secrets.removeSecret(for: keyAccount(for: kind))
            keyStates[kind] = .missing
        } catch {
            keyStates[kind] = .unavailable(Self.describe(error))
        }
    }

    static func describe(_ error: any Error) -> String {
        // The message of the system, in its language; the view says that the key cannot be stored. It never holds the key.
        if case .secretStore(let detail)? = error as? AgentError { return detail }
        return (error as NSError).localizedDescription
    }

    // MARK: Model and folders

    public func setModel(_ id: String) {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        update { $0.model = trimmed.isEmpty ? ClaudeConfiguration.defaultModel : trimmed }
    }

    // MARK: Provider

    /// The model of a provider: the one the user chose, or the default of the provider.
    public func model(for kind: ProviderKind) -> String {
        if kind == .anthropic { return settings.model }
        let stored = settings.providerModels[ProviderChoice(kind).rawValue]
        return stored.flatMap { $0.isEmpty ? nil : $0 } ?? kind.defaultModel
    }

    /// Sets the model of a provider; an empty ID brings the default back.
    public func setModel(_ id: String, for kind: ProviderKind) {
        if kind == .anthropic { return setModel(id) }
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        update { $0.providerModels[ProviderChoice(kind).rawValue] = trimmed.isEmpty ? nil : trimmed }
    }

    /// Chooses the provider a new conversation starts with.
    public func setProvider(_ choice: ProviderChoice) {
        update { $0.provider = choice }
    }

    /// The address of Ollama as the settings hold it (the default one when none was set).
    public var ollamaURL: URL { settings.ollamaURL ?? ProviderKind.ollama.defaultBaseURL }

    /// Sets the address of Ollama. An empty text brings the default back. Only a loopback address is accepted
    /// (Ollama runs on this machine); returns whether the text was accepted.
    @discardableResult
    public func setOllamaURL(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            update { $0.ollamaURL = nil }
            return true
        }
        guard let url = URL(string: trimmed), ProviderCatalog.isValidOllamaEndpoint(url) else { return false }
        update { $0.ollamaURL = url == ProviderKind.ollama.defaultBaseURL ? nil : url }
        return true
    }

    /// The provider of a choice with the model and the address of the settings. The key is not part of it: the
    /// provider reads it from the secret store for every request.
    public func selection(for choice: ProviderChoice) -> ProviderSelection {
        let kind = choice.kind
        return ProviderSelection(
            choice: choice, model: model(for: kind), baseURL: kind == .ollama ? ollamaURL : nil)
    }

    /// The provider of a choice with the model and the address of the settings that apply to a vault.
    public func selection(for choice: ProviderChoice, vault: UUID?) -> ProviderSelection {
        let kind = choice.kind
        let current = settings(for: vault)
        let model =
            kind == .anthropic
            ? current.model
            : current.providerModels[choice.rawValue].flatMap { $0.isEmpty ? nil : $0 } ?? kind.defaultModel
        let address = current.ollamaURL ?? ProviderKind.ollama.defaultBaseURL
        let stored = current.providerEfforts[choice.rawValue].flatMap(AgentEffort.init(rawValue:))
        let effort = kind.resolvedEffort(stored: stored, model: model)
        return ProviderSelection(
            choice: choice, model: model, baseURL: kind == .ollama ? address : nil, effort: effort)
    }

    /// The provider of the direct API for the choice.
    public func makeProvider(for choice: ProviderChoice) -> (any AgentProvider)? {
        selection(for: choice).makeRemoteProvider(secrets: secrets)
    }

    /// The provider chosen in the settings.
    public func makeSelectedProvider() -> (any AgentProvider)? { makeProvider(for: settings.provider) }

    /// Adds a folder to the excluded ones of a vault (a vault-relative path; `.` and `..` are refused, slashes at the
    /// ends dropped). Returns whether the list changed.
    @discardableResult
    public func addExcludedFolder(_ path: String, for vault: UUID? = nil) -> Bool {
        guard let folder = Self.normalizedFolder(path), !settings(for: vault).excludedFolders.contains(folder) else {
            return false
        }
        updateSettings(for: vault) { $0.excludedFolders.append(folder) }
        return true
    }

    public func removeExcludedFolder(_ path: String, for vault: UUID? = nil) {
        updateSettings(for: vault) { $0.excludedFolders.removeAll { $0 == path } }
    }

    public static func normalizedFolder(_ path: String) -> String? {
        let parts = VaultPath.components(path)
        guard !parts.isEmpty, !parts.contains("."), !parts.contains("..") else { return nil }
        return parts.joined(separator: "/")
    }

    func update(_ change: (inout AgentSettings) -> Void) {
        var changed = settings
        change(&changed)
        guard changed != settings else { return }
        settings = changed
        store.save(changed)
    }
}
