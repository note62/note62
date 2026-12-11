import AgentKit
import Foundation
import Observation
import VaultKit

/// What the user chose about the agent (docs/09, "Nastavení > Agent"). The API key is not here: it lives only in
/// the `SecretStore` (the Keychain), never in a file, a default or a log.
public struct AgentSettings: Sendable, Codable, Equatable {
    /// The model ID used for the API (docs/08: the newest Sonnet by default).
    public var model = ClaudeConfiguration.defaultModel
    /// Vault-relative folders the agent never sees (docs/08, "Soukromí"). They apply to every vault.
    public var excludedFolders: [String] = []
    /// The ACP agents the user set up (docs/08, "Spuštění"). Their secret variables are not here, see `ACPAgentSetting`.
    public var acpAgents: [ACPAgentSetting] = []
    /// The agent a new conversation starts with: the ID of one of `acpAgents`, `nil` for the direct API.
    public var defaultAgentID: String?

    public init() {}

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = AgentSettings()
        model = (try? container.decodeIfPresent(String.self, forKey: .model)) ?? defaults.model
        excludedFolders = (try? container.decodeIfPresent([String].self, forKey: .excludedFolders)) ?? []
        acpAgents = (try? container.decodeIfPresent([ACPAgentSetting].self, forKey: .acpAgents)) ?? []
        defaultAgentID = try? container.decodeIfPresent(String.self, forKey: .defaultAgentID)
    }
}

/// Where the settings live.
public protocol AgentSettingsStore: Sendable {
    func load() -> AgentSettings
    func save(_ settings: AgentSettings)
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
    }
}

/// Settings kept in memory (tests, previews).
public final class MemoryAgentSettingsStore: AgentSettingsStore, @unchecked Sendable {
    private let lock = NSLock()
    private var settings: AgentSettings

    public init(_ settings: AgentSettings = AgentSettings()) { self.settings = settings }

    public func load() -> AgentSettings { lock.withLock { settings } }
    public func save(_ settings: AgentSettings) { lock.withLock { self.settings = settings } }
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
    public internal(set) var keyState: APIKeyState = .unknown
    /// Accounts of the secret variables of ACP agents that have a stored value.
    public internal(set) var acpSecretsStored: Set<String> = []
    @ObservationIgnored public let secrets: any SecretStore
    @ObservationIgnored private let store: any AgentSettingsStore
    @ObservationIgnored private let account: String

    /// The models the settings offer (any other ID can be typed).
    public static let knownModels = ClaudeConfiguration.knownModels

    public init(
        store: any AgentSettingsStore, secrets: any SecretStore, account: String = ClaudeConfiguration().apiKeyAccount
    ) {
        self.store = store
        self.secrets = secrets
        self.account = account
        settings = store.load()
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

    /// The account name of the key in the secret store.
    public var keyAccount: String { account }

    // MARK: Key

    /// Looks the key up (the value is dropped at once).
    public func refreshKey() async {
        do {
            keyState = try await secrets.secret(for: account) == nil ? .missing : .stored
        } catch {
            keyState = .unavailable(Self.describe(error))
        }
    }

    /// Stores the key. Leading and trailing white space (a pasted newline) is dropped; an empty value changes
    /// nothing. Returns whether the key was stored.
    @discardableResult
    public func saveKey(_ key: String) async -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        do {
            try await secrets.setSecret(trimmed, for: account)
            keyState = .stored
            return true
        } catch {
            keyState = .unavailable(Self.describe(error))
            return false
        }
    }

    public func removeKey() async {
        do {
            try await secrets.removeSecret(for: account)
            keyState = .missing
        } catch {
            keyState = .unavailable(Self.describe(error))
        }
    }

    static func describe(_ error: any Error) -> String {
        // `AgentError` messages never contain the key.
        (error as? AgentError)?.description ?? (error as NSError).localizedDescription
    }

    // MARK: Model and folders

    public func setModel(_ id: String) {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        update { $0.model = trimmed.isEmpty ? ClaudeConfiguration.defaultModel : trimmed }
    }

    /// Adds a folder (a vault-relative path; `.` and `..` are refused, slashes at the ends dropped). Returns
    /// whether the list changed.
    @discardableResult
    public func addExcludedFolder(_ path: String) -> Bool {
        guard let folder = Self.normalizedFolder(path), !settings.excludedFolders.contains(folder) else {
            return false
        }
        update { $0.excludedFolders.append(folder) }
        return true
    }

    public func removeExcludedFolder(_ path: String) {
        update { $0.excludedFolders.removeAll { $0 == path } }
    }

    static func normalizedFolder(_ path: String) -> String? {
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
