import AgentKit
import Foundation

/// An ACP agent of the settings (docs/09, "Nastavení > Agent"): how to start it. Variables whose values are secret
/// (API keys of the agent) are only listed by name in `secretVariables`; the values live in the `SecretStore`
/// (the Keychain) and never in the defaults or a log.
public struct ACPAgentSetting: Sendable, Codable, Equatable, Identifiable {
    public var id: String
    public var name: String
    /// A command looked up in the PATH of the login shell (`claude-code-acp`), or an absolute path.
    public var executable: String
    public var arguments: [String]
    /// Variables that are not secret (name and value).
    public var environment: [String: String]
    /// Names of the variables whose values are in the secret store.
    public var secretVariables: [String]

    public init(
        id: String, name: String, executable: String, arguments: [String] = [], environment: [String: String] = [:],
        secretVariables: [String] = []
    ) {
        self.id = id
        self.name = name
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.secretVariables = secretVariables
    }

    /// A preset of AgentKit (`ACPAgentCommand.presets`) as a setting the user can change.
    public init(preset: ACPAgentCommand) {
        self.init(
            id: preset.id, name: preset.name, executable: preset.executable, arguments: preset.arguments,
            environment: preset.environment)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? id
        executable = (try? container.decodeIfPresent(String.self, forKey: .executable)) ?? ""
        arguments = (try? container.decodeIfPresent([String].self, forKey: .arguments)) ?? []
        environment = (try? container.decodeIfPresent([String: String].self, forKey: .environment)) ?? [:]
        secretVariables = (try? container.decodeIfPresent([String].self, forKey: .secretVariables)) ?? []
    }

    /// The command without the secrets.
    var command: ACPAgentCommand {
        ACPAgentCommand(
            id: id, name: name, executable: executable, arguments: arguments, environment: environment)
    }
}

/// Arguments of a command as one line of text: spaces separate them, quotes (`"` or `'`) keep spaces together and a
/// backslash takes the next character as it is (no shell is involved, nothing is expanded).
public enum ACPArguments {
    public static func parse(_ line: String) -> [String] {
        var arguments: [String] = []
        var current = ""
        var started = false
        var quote: Character?
        var escaped = false
        for character in line {
            if escaped {
                current.append(character)
                escaped = false
            } else if character == "\\" && quote != "'" {
                escaped = true
                started = true
            } else if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                started = true
            } else if character.isWhitespace {
                if started { arguments.append(current) }
                current = ""
                started = false
            } else {
                current.append(character)
                started = true
            }
        }
        if started { arguments.append(current) }
        return arguments
    }

    /// The inverse of `parse`: arguments with spaces or quotes are quoted.
    public static func format(_ arguments: [String]) -> String {
        arguments.map { argument in
            guard argument.isEmpty || argument.contains(where: { $0.isWhitespace || "\"'\\".contains($0) }) else {
                return argument
            }
            let escaped = argument.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }.joined(separator: " ")
    }
}

/// Whether local agents can be started at all.
public enum ACPSupport {
    /// The Mac App Store build runs in the App Sandbox, which forbids starting an agent (ADR 0004). Only the
    /// sandbox sets this variable, the same check `ACPAgentProcess.launch` makes.
    public static var isSandboxed: Bool {
        isSandboxed(isDirectBuild: false)
    }

    /// Whether the running build is sandboxed. The direct version (`NOTE62_DIRECT`, no App Sandbox) says so itself
    /// with `isDirectBuild`, so it never falls back to the sandbox message; otherwise the environment decides.
    public static func isSandboxed(
        isDirectBuild: Bool, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        !isDirectBuild && environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }
}

extension AgentSettingsModel {
    /// A valid name of an environment variable.
    public static func isValidVariableName(_ name: String) -> Bool {
        func isLetter(_ char: Character) -> Bool { char.isASCII && char.isLetter }
        guard let first = name.first, first == "_" || isLetter(first) else { return false }
        return name.allSatisfy { $0 == "_" || isLetter($0) || ($0.isASCII && $0.isNumber) }
    }

    /// The account of a secret variable of an agent in the secret store.
    public func secretAccount(agent: String, variable: String) -> String { "acp.\(agent).\(variable)" }

    // MARK: List of agents

    // The list belongs to the settings that apply to `vault`: its own when it has them, otherwise the global ones.

    public func acpAgent(_ id: String, for vault: UUID? = nil) -> ACPAgentSetting? {
        settings(for: vault).acpAgents.first { $0.id == id }
    }

    /// Adds an agent made from a preset. Returns its ID (a preset that is already in the list gets a new ID).
    @discardableResult
    public func addACPAgent(preset: ACPAgentCommand, for vault: UUID? = nil) -> String {
        var agent = ACPAgentSetting(preset: preset)
        agent.id = Self.uniqueAgentID(preset.id, taken: takenAgentIDs(for: vault))
        updateSettings(for: vault) { $0.acpAgents.append(agent) }
        return agent.id
    }

    /// Adds an empty agent for the user to fill in. Returns its ID.
    @discardableResult
    public func addACPAgent(named name: String, for vault: UUID? = nil) -> String {
        let id = Self.uniqueAgentID("custom", taken: takenAgentIDs(for: vault))
        updateSettings(for: vault) { $0.acpAgents.append(ACPAgentSetting(id: id, name: name, executable: "")) }
        return id
    }

    /// The IDs a new agent must not take: the secrets are kept under the ID of the agent, so agents made on their own
    /// in different scopes (the global settings, the vaults with settings of their own) get different IDs. Only a
    /// copy of the global list (made when a vault is converted) shares them.
    private func takenAgentIDs(for vault: UUID?) -> [String] {
        var ids = settings(for: vault).acpAgents.map(\.id) + settings.acpAgents.map(\.id)
        for other in store.overrideVaults() { ids += override(for: other)?.acpAgents.map(\.id) ?? [] }
        return ids
    }

    private static func uniqueAgentID(_ base: String, taken ids: [String]) -> String {
        let taken = Set(ids)
        guard taken.contains(base) else { return base }
        var number = 2
        while taken.contains("\(base)-\(number)") { number += 1 }
        return "\(base)-\(number)"
    }

    /// Replaces the agent with this ID (names and the command are trimmed; the ID and the secret variables stay).
    public func updateACPAgent(_ agent: ACPAgentSetting, for vault: UUID? = nil) {
        let agents = settings(for: vault).acpAgents
        guard let position = agents.firstIndex(where: { $0.id == agent.id }) else { return }
        var clean = agent
        clean.name = agent.name.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.executable = agent.executable.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.secretVariables = agents[position].secretVariables
        // A name that is a secret variable never goes back to the plain settings (an editor may hold a stale copy).
        let secrets = Set(clean.secretVariables)
        clean.environment = agent.environment.filter { Self.isValidVariableName($0.key) && !secrets.contains($0.key) }
        updateSettings(for: vault) { $0.acpAgents[position] = clean }
    }

    /// Whether another scope than `vault` (the global settings, or the settings of another vault) has an agent
    /// with this ID that keeps the secret variable: the secrets live under the ID of the agent, so those copies
    /// share them.
    private func isSecretUsedElsewhere(agent id: String, variable: String, besides vault: UUID?) -> Bool {
        func uses(_ settings: AgentSettings) -> Bool {
            settings.acpAgents.contains { $0.id == id && $0.secretVariables.contains(variable) }
        }
        let ownScope = vault.flatMap { usesOwnSettings($0) ? $0 : nil }
        // The global list is only the source of the copies made at the conversion: once it is done, it holds no secret.
        if ownScope != nil, !legacyMigrated, uses(settings) { return true }
        return store.overrideVaults().contains { other in
            other != ownScope && override(for: other).map(uses) == true
        }
    }

    /// Removes the agent. Its secrets go with it, unless another scope (the global settings or a vault with settings
    /// of its own) still has an agent with this ID that keeps them.
    public func removeACPAgent(_ id: String, for vault: UUID? = nil) async {
        guard let agent = acpAgent(id, for: vault) else { return }
        for variable in agent.secretVariables
        where !isSecretUsedElsewhere(agent: id, variable: variable, besides: vault) {
            try? await secrets.removeSecret(for: secretAccount(agent: id, variable: variable))
            acpSecretsStored.remove(secretAccount(agent: id, variable: variable))
        }
        updateSettings(for: vault) {
            $0.acpAgents.removeAll { $0.id == id }
            if $0.defaultAgentID == id { $0.defaultAgentID = nil }
        }
    }

    /// The agent a new conversation starts with; `nil` is the direct API.
    public func setDefaultAgent(_ id: String?, for vault: UUID? = nil) {
        let valid = id.flatMap { acpAgent($0, for: vault) }?.id
        updateSettings(for: vault) { $0.defaultAgentID = valid }
    }

    // MARK: Secret variables

    /// Stores the value of a secret variable of the agent (the variable is added to the agent). Returns whether it
    /// was stored. The value is not kept.
    @discardableResult
    public func saveACPSecret(agent id: String, variable: String, value: String, for vault: UUID? = nil) async -> Bool {
        let name = variable.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidVariableName(name), !trimmed.isEmpty, acpAgent(id, for: vault) != nil else { return false }
        let account = secretAccount(agent: id, variable: name)
        do {
            try await secrets.setSecret(trimmed, for: account)
        } catch {
            keyState = .unavailable(AgentSettingsModel.describe(error))
            return false
        }
        // The agent may have been removed while the secret was being stored (the position from before the await
        // would be stale): it is looked up again, and a secret of an agent that is gone is not kept.
        guard let position = settings(for: vault).acpAgents.firstIndex(where: { $0.id == id }) else {
            try? await secrets.removeSecret(for: account)
            return false
        }
        updateSettings(for: vault) {
            $0.acpAgents[position].environment[name] = nil
            if !$0.acpAgents[position].secretVariables.contains(name) {
                $0.acpAgents[position].secretVariables.append(name)
            }
        }
        // The secret lives under the ID of the agent, so a plain value of the variable must not stay in any copy of
        // the agent (the global settings, the vaults with settings of their own).
        func dropPlain(_ settings: inout AgentSettings) {
            for position in settings.acpAgents.indices where settings.acpAgents[position].id == id {
                settings.acpAgents[position].environment[name] = nil
                // The Keychain item is keyed by the ID of the agent, not by the scope, so every copy can use it: it
                // keeps a reference to it (the launch reads only the variables listed here).
                if !settings.acpAgents[position].secretVariables.contains(name) {
                    settings.acpAgents[position].secretVariables.append(name)
                }
            }
        }
        update(dropPlain)
        for other in store.overrideVaults() { updateSettings(for: other, dropPlain) }
        acpSecretsStored.insert(account)
        return true
    }

    public func removeACPSecret(agent id: String, variable: String, for vault: UUID? = nil) async {
        let account = secretAccount(agent: id, variable: variable)
        if !isSecretUsedElsewhere(agent: id, variable: variable, besides: vault) {
            try? await secrets.removeSecret(for: account)
            acpSecretsStored.remove(account)
        }
        guard let position = settings(for: vault).acpAgents.firstIndex(where: { $0.id == id }) else { return }
        updateSettings(for: vault) { $0.acpAgents[position].secretVariables.removeAll { $0 == variable } }
    }

    /// Looks up which secret variables have a stored value (of the global agents and of the vault's own).
    public func refreshACPSecrets(for vault: UUID? = nil) async {
        var stored = Set<String>()
        var agents = settings.acpAgents
        if let vault, let own = override(for: vault) { agents += own.acpAgents }
        for agent in agents {
            for variable in agent.secretVariables {
                let account = secretAccount(agent: agent.id, variable: variable)
                if (try? await secrets.secret(for: account)) != nil { stored.insert(account) }
            }
        }
        acpSecretsStored = stored
    }

    public func hasACPSecret(agent: String, variable: String) -> Bool {
        acpSecretsStored.contains(secretAccount(agent: agent, variable: variable))
    }

    /// The command to start the agent with the values of its secret variables from the secret store. A variable
    /// without a value is left out (the agent then complains itself).
    func launchCommand(for id: String) async -> ACPAgentCommand? {
        guard let agent = acpAgent(id) else { return nil }
        var command = agent.command
        for variable in agent.secretVariables {
            if let value = try? await secrets.secret(for: secretAccount(agent: id, variable: variable)) {
                command.environment[variable] = value
            }
        }
        return command
    }
}
