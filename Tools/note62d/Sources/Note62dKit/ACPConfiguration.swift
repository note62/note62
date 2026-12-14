import Foundation

/// One agent the server offers to remote clients (docs/08, "Vzdálení agenti"; docs/13, "Vzdálení ACP agenti"): a
/// name the client asks for (`X-Note62-Agent`) and the command that speaks ACP over stdio.
public struct ACPAgentConfiguration: Sendable, Equatable {
    /// The name in the header of the client: letters, digits, `.`, `-` and `_`, at most 64.
    public var name: String
    public var command: String
    /// The arguments; `{cwd}` is replaced by the folder of the working copy (for a wrapper that sandboxes the agent).
    public var arguments: [String]
    /// Variables the agent gets besides the few the server passes on (see ``ACPEnvironment``); `{cwd}` is replaced.
    public var environment: [String: String]
    /// Variables of the server's own environment that are passed on (an API key kept out of the file).
    public var passEnvironment: [String]
    /// The vaults the agent works on; nil means every vault.
    public var vaults: [String]?
    /// The agent for a client that names none (the first one when none is marked).
    public var isDefault: Bool
    /// The administrator vouches that the agent cannot reach the vault, the configuration and the state of the server
    /// by any other way than its working copy (a wrapper in `command` that restricts its file system, or a process or
    /// container of its own). Only then does the server announce that it enforces the permission level and the excluded
    /// folders (`hello`); for any other agent the client refuses to connect.
    public var isIsolated: Bool

    public init(
        name: String, command: String, arguments: [String] = [], environment: [String: String] = [:],
        passEnvironment: [String] = [], vaults: [String]? = nil, isDefault: Bool = false,
        isIsolated: Bool = false
    ) {
        self.name = name
        self.command = command
        self.arguments = arguments
        self.environment = environment
        self.passEnvironment = passEnvironment
        self.vaults = vaults
        self.isDefault = isDefault
        self.isIsolated = isIsolated
    }

    static func isValidName(_ name: String) -> Bool {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return (1...64).contains(name.count) && name.allSatisfy(allowed.contains)
    }
}

/// The remote ACP agents of the instance (`[acp]`, `[[acp.agents]]`). Off by default: with no agent the address
/// `<vault>/.note62d/acp` does not exist and `acp` is not among the features the server announces.
public struct ACPConfiguration: Sendable, Equatable {
    public var agents: [ACPAgentConfiguration] = []
    /// Open connections one token may have, and all tokens together.
    public var connectionsPerToken = 2
    public var connections = 4
    /// How long a client has to send `configure` after the hello.
    public var configureTimeout: TimeInterval = 10
    /// How long an agent gets after SIGTERM before SIGKILL (the whole process group gets both).
    public var terminateGrace: TimeInterval = 5
    /// The working copy a session starts with: at most this many files and bytes, each file at most `maxFileBytes`.
    /// A vault that does not fit is refused (close code 4500) instead of being given in part.
    public var maxSnapshotFiles = 50_000
    public var maxSnapshotBytes = 512 * 1_048_576
    public var maxFileBytes = 8 * 1_048_576
    /// The most files one write-back (after a turn, at the end) applies; the rest waits for the next one.
    public var maxChangesPerSync = 500
    /// The most deletions one write-back applies. Lower than the writes: a copy that was emptied by mistake must not
    /// empty the vault (a deletion reaches every device). The rest of them is not applied.
    public var maxDeletesPerSync = 50
    /// The most notes one session applies in all (the end of the session included): a tree of tools left in the copy
    /// (`npm install`) must not fill the vault. What is over it is not applied and is named in the audit log.
    public var maxChangesPerSession = 5000
    /// Where the working copies are made (a folder that is not inside a vault); nil is the temporary folder of the system.
    public var workDirectory: String?
    /// The largest message of either direction (docs/08, the protocol: 16 MiB).
    public static let maxMessageBytes = 16 * 1_048_576
    /// The most `conflict` events the client is told after one turn (the rest is in the audit log).
    static let maxConflictEvents = 100

    public init() {}

    public var isEnabled: Bool { !agents.isEmpty }

    /// The agents a vault offers, in the order of the file.
    public func agents(for vault: String) -> [ACPAgentConfiguration] {
        agents.filter { $0.vaults?.contains(vault) ?? true }
    }

    /// The agent a client asked for (by name), or the default one of the vault; nil when there is none.
    public func agent(named name: String?, vault: String) -> ACPAgentConfiguration? {
        let offered = agents(for: vault)
        if let name { return offered.first { $0.name == name } }
        return offered.first { $0.isDefault } ?? offered.first
    }
}

extension ServerConfiguration {
    static let acpKeys: Set<String> = [
        "connections", "connections_per_token", "configure_timeout_seconds", "terminate_grace_seconds",
        "max_snapshot_files", "max_snapshot_bytes", "max_file_bytes",
        "max_changes_per_sync", "max_changes_per_session",
        "max_deletes_per_sync",
        "work_dir", "agents",
    ]
    static let agentKeys: Set<String> = [
        "name", "command", "args", "env", "pass_env", "vaults", "default", "isolated",
    ]

    /// `[acp]` and `[[acp.agents]]`.
    static func applyACP(file: [String: TOMLValue], to result: inout ServerConfiguration) throws {
        let section = try section("acp", in: file)
        try reject(unknown: section, allowed: acpKeys, in: "[acp]")
        var acp = ACPConfiguration()
        func number(_ key: String, _ range: ClosedRange<Int>, _ current: Int) throws -> Int {
            guard let value = try int(key, in: section, "[acp]") else { return current }
            guard range.contains(value) else {
                throw ConfigurationError("[acp] \(key) must be \(range.lowerBound) to \(range.upperBound).")
            }
            return value
        }
        acp.connections = try number("connections", 1...1000, acp.connections)
        acp.connectionsPerToken = try number("connections_per_token", 1...1000, acp.connectionsPerToken)
        acp.configureTimeout = TimeInterval(try number("configure_timeout_seconds", 1...600, 10))
        acp.terminateGrace = TimeInterval(try number("terminate_grace_seconds", 1...600, 5))
        acp.maxSnapshotFiles = try number("max_snapshot_files", 1...10_000_000, acp.maxSnapshotFiles)
        acp.maxSnapshotBytes = try number("max_snapshot_bytes", 1_048_576...Int.max / 2, acp.maxSnapshotBytes)
        acp.maxFileBytes = try number("max_file_bytes", 4096...1_073_741_824, acp.maxFileBytes)
        acp.maxChangesPerSync = try number("max_changes_per_sync", 1...100_000, acp.maxChangesPerSync)
        acp.maxChangesPerSession = try number("max_changes_per_session", 1...10_000_000, acp.maxChangesPerSession)
        acp.maxDeletesPerSync = try number("max_deletes_per_sync", 1...100_000, acp.maxDeletesPerSync)
        acp.workDirectory = try string("work_dir", in: section, "[acp]")
        if let folder = acp.workDirectory, !folder.hasPrefix("/") {
            throw ConfigurationError("[acp] work_dir must be an absolute path.")
        }
        for item in try tables(section["agents"], "[[acp.agents]]") {
            acp.agents.append(try agent(item))
        }
        try validate(acp.agents)
        result.acp = acp
    }

    private static func agent(_ item: [String: TOMLValue]) throws -> ACPAgentConfiguration {
        try reject(unknown: item, allowed: agentKeys, in: "[[acp.agents]]")
        guard let name = try string("name", in: item, "[[acp.agents]]"),
            let command = try string("command", in: item, "[[acp.agents]]")
        else { throw ConfigurationError("Every [[acp.agents]] entry needs name and command.") }
        guard ACPAgentConfiguration.isValidName(name) else {
            throw ConfigurationError(
                "Agent '\(name)': the name has 1 to 64 letters, digits, '.', '-' and '_' (the client sends it in a header)."
            )
        }
        guard !command.isEmpty, !command.contains("\0"), !command.hasPrefix("-") else {
            throw ConfigurationError("Agent '\(name)': the command must be a program, not empty and not an option.")
        }
        var environment: [String: String] = [:]
        if let value = item["env"] {
            guard let table = value.tableValue, table.values.allSatisfy({ $0.stringValue != nil }) else {
                throw ConfigurationError("Agent '\(name)': env must be a table of strings.")
            }
            environment = table.compactMapValues(\.stringValue)
        }
        let passed = try strings("pass_env", in: item, "[[acp.agents]]") ?? []
        for variable in Array(environment.keys) + passed {
            guard ACPEnvironment.isValidName(variable) else {
                throw ConfigurationError("Agent '\(name)': '\(variable)' is not a name of an environment variable.")
            }
            guard !variable.hasPrefix("NOTE62D_") else {
                throw ConfigurationError(
                    "Agent '\(name)': the variables NOTE62D_* hold the secrets of the server and are never given to an agent."
                )
            }
        }
        return ACPAgentConfiguration(
            name: name, command: command, arguments: try strings("args", in: item, "[[acp.agents]]") ?? [],
            environment: environment, passEnvironment: passed,
            vaults: try strings("vaults", in: item, "[[acp.agents]]"),
            isDefault: try bool("default", in: item, "[[acp.agents]]") ?? false,
            isIsolated: try bool("isolated", in: item, "[[acp.agents]]") ?? false)
    }

    private static func validate(_ agents: [ACPAgentConfiguration]) throws {
        var names = Set<String>()
        for agent in agents where !names.insert(agent.name).inserted {
            throw ConfigurationError("Two agents are named '\(agent.name)'.")
        }
        if let vaults = agents.first(where: { $0.vaults?.isEmpty == true }) {
            throw ConfigurationError("Agent '\(vaults.name)' has an empty vaults list.")
        }
    }

    /// The vaults an agent names must exist; one default per vault at most.
    func validateACPVaults() throws {
        let names = Set(vaults.map(\.name))
        for agent in acp.agents {
            if let unknown = agent.vaults?.first(where: { !names.contains($0) }) {
                throw ConfigurationError("Agent '\(agent.name)' names the unknown vault '\(unknown)'.")
            }
        }
        for vault in vaults where acp.agents(for: vault.name).filter(\.isDefault).count > 1 {
            throw ConfigurationError("The vault '\(vault.name)' has more than one default agent.")
        }
    }
}
