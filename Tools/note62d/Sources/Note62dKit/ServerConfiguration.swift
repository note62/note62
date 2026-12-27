import Foundation
import MCPKit

/// What a bearer token may do (docs/13, "MCP server").
public enum Permission: String, Sendable, Equatable {
    /// Read-only tools.
    case read
    /// Read and write tools.
    case write
}

/// A token of the MCP endpoint: a name (for logs and the audit log) and a permission.
public struct AccessToken: Sendable, Equatable {
    public var name: String
    public var secret: String
    public var permission: Permission
    /// The vaults the token opens; `nil` means every vault (allowed only while there is one vault).
    public var vaults: [String]?
    /// What the token may be used for. A token without scopes is an MCP token only: the sync token of the app
    /// (WebDAV reads and writes the whole vault, attachments and locked files included) is a token of its own.
    public var scopes: Set<Scope>
    /// What a `write` token's changes do: `direct` changes the vault, `proposals` leaves each change as a proposal note in
    /// the inbox (configuration `permission = "propose"`).
    public var writeMode: WriteMode
    /// The folder an upload key adds files to, and whether it makes a note for each.
    public var uploadFolder: String?
    public var uploadNote: Bool

    public enum WriteMode: String, Sendable, Equatable {
        case direct
        case proposals
    }

    public enum Scope: String, Sendable, Equatable, CaseIterable {
        case mcp
        case dav
        /// The remote ACP agent (`<vault>/.note62d/acp`, docs/08). A scope of its own: the agent runs on the server and
        /// reads a copy of the vault, so it is never granted by the scopes of MCP or of the sync client.
        case acp
        /// Adding files to one folder over HTTP and nothing else (an upload key of a service, docs/13).
        case upload
    }

    public init(
        name: String, secret: String, permission: Permission, vaults: [String]? = nil,
        scopes: Set<Scope> = [.mcp], writeMode: WriteMode = .direct,
        uploadFolder: String? = nil, uploadNote: Bool = false
    ) {
        self.uploadFolder = uploadFolder
        self.uploadNote = uploadNote
        self.name = name
        self.secret = secret
        self.permission = permission
        self.vaults = vaults
        self.scopes = scopes
        self.writeMode = writeMode
    }

    func opens(_ vault: String) -> Bool {
        vaults?.contains(vault) ?? true
    }
}

/// One vault served by the instance (docs/13, "Více vaultů"). Everything below a vault (index, change log, MCP
/// sessions, calendar cache) belongs to it alone.
public struct VaultConfiguration: Sendable, Equatable {
    /// The name used in addresses (`/v/<name>/dav`); see ``ServerConfiguration/validatedVaultName(_:)``.
    public var name: String
    public var path: String
    public var indexDirectory: String?
    public var excludedFolders: [String] = []
    /// Where the version history of agent writes and the audit log live (docs/13); never inside a vault.
    public var stateDirectory: String?
    /// Where the vault key of the encrypted transport is read from (ADR 0008); nil: `encryption/vault.key` in the state
    /// folder. Never inside a vault.
    public var encryptionKeyFile: String?
    /// The vault must be served in the encrypted transport: without the header and the key the synchronization is
    /// locked and never plain. A configured key file means the same (``requiresEncryption``).
    public var encryptionRequired = false
    /// A client may replace the header (change the password) over the network (ADR 0008).
    public var encryptionHeaderWrites = true
    /// This vault may be opened in a folder that is not a vault yet (and is set up there). The server-wide
    /// ``ServerConfiguration/allowInit`` allows it for every vault.
    public var allowInit = false

    public var requiresEncryption: Bool { encryptionRequired || encryptionKeyFile != nil }

    public init(
        name: String, path: String, indexDirectory: String? = nil, excludedFolders: [String] = [],
        stateDirectory: String? = nil
    ) {
        self.name = name
        self.path = path
        self.indexDirectory = indexDirectory
        self.excludedFolders = excludedFolders
        self.stateDirectory = stateDirectory
    }
}

/// One channel of the iCal feed (docs/13, "iCal export úkolů"). Its token is in the URL and gives access to
/// this feed only, never to the MCP endpoint.
public struct CalendarFeed: Sendable, Equatable {
    public var name: String
    public var secret: String
    /// The vault of the feed; `nil` is the only vault (a configuration with several vaults names it).
    public var vault: String?
    public var folder: String?
    public var tag: String?
    /// Several include tags (OR) and exclude tags (`tags`, `exclude_tags`); `tag` and `tags` do not go together.
    public var tags: [String] = []
    public var excludeTags: [String] = []
    public var eventMinutes = 15
    public var alarmMinutesBefore: Int?
    public var completedDays: Int?
    /// Every task is an all-day event on its due date, also a task with a time (`all_day`).
    public var allDay = false
    /// The feed is read with `Authorization: Basic` (the secret is the password) at `/ical/<name>/tasks.ics`, so the
    /// secret is not in the address; the other feeds carry it in the address.
    public var basicAuth = false

    public init(name: String, secret: String) {
        self.name = name
        self.secret = secret
    }
}

public struct ConfigurationError: Error, Equatable, CustomStringConvertible {
    public var message: String

    public init(_ message: String) {
        self.message = message
    }

    public var description: String { message }
}

/// The configuration of `note62d`: the file `note62d.toml` with environment variables on top (docs/13).
///
/// ```toml
/// [vault]
/// path = "/data/vault"          # NOTE62D_VAULT
/// index_dir = "/data/index"     # NOTE62D_INDEX_DIR
/// exclude = ["Private"]         # NOTE62D_EXCLUDE (comma separated)
/// allow_init = false            # NOTE62D_ALLOW_INIT
///
/// [server]
/// host = "127.0.0.1"            # NOTE62D_HOST
/// port = 8062                   # NOTE62D_PORT
/// timezone = "Europe/Prague"    # NOTE62D_TIMEZONE
/// allowed_origins = []          # NOTE62D_ALLOWED_ORIGINS (comma separated)
///
/// [[tokens]]                    # NOTE62D_TOKENS = "name:read:secret,name2:write:secret2"
/// name = "claude"
/// token = "…"
/// permission = "read"
///
/// [[ical.feeds]]                # NOTE62D_ICAL_FEEDS = "name:secret,…" (all tasks)
/// name = "work"
/// token = "…"
/// folder = "Work"
/// ```
public struct ServerConfiguration: Sendable, Equatable {
    public static let defaultPort = 8062
    /// Shorter secrets are refused: a token is the only thing between the vault and the network.
    public static let minimumTokenLength = 20

    /// The name of the vault of the old single-vault configuration (`[vault]`).
    public static let defaultVaultName = "default"
    /// Names that would collide with a fixed address.
    static let reservedVaultNames: Set<String> = ["v", "healthz", "mcp", "ical", "dav"]
    /// Default limit of a WebDAV request body (a file); proxies in front often have their own, lower one.
    public static let defaultMaxRequestBytes = 100 * 1_048_576

    /// Every vault of the instance, at least one.
    public var vaults: [VaultConfiguration]
    /// The vault that is also served at the addresses without the `/v/<name>` prefix (the `[vault]` section).
    public var defaultVault: String?
    public var allowInit = false
    /// WebDAV sync server (`<base>/dav/`).
    public var davEnabled = false
    public var maxRequestBytes = ServerConfiguration.defaultMaxRequestBytes
    /// Believe `X-Forwarded-Prefix` (set it only behind a reverse proxy that sets them).
    public var trustForwardedHeaders = false
    /// A path the server is reachable under when the proxy does not strip it and sends no `X-Forwarded-Prefix`.
    public var publicPath = ""

    /// The first vault, for the single-vault code and tests.
    public var vaultPath: String {
        get { vaults[0].path }
        set { vaults[0].path = newValue }
    }
    public var indexDirectory: String? {
        get { vaults[0].indexDirectory }
        set { vaults[0].indexDirectory = newValue }
    }
    public var excludedFolders: [String] {
        get { vaults[0].excludedFolders }
        set { vaults[0].excludedFolders = newValue }
    }
    public var host = "127.0.0.1"
    public var port = ServerConfiguration.defaultPort
    public var timeZone = TimeZone(identifier: "UTC") ?? .gmt
    public var allowedOrigins: [String] = []
    public var tokens: [AccessToken] = []
    public var feeds: [CalendarFeed] = []
    /// The audit log rotates when it grows over this many bytes and keeps this many older files.
    public var auditMaxBytes = 5 * 1_048_576
    public var auditKeep = 5
    public var uploads = UploadConfiguration()
    public var limits = WriteLimits()
    /// The metrics endpoint and the protection of `/healthz` (`[monitoring]`).
    public var monitoring = MonitoringConfiguration()
    /// Limits of requests and of failed logins (`[rate_limit]`).
    public var rateLimit = RateLimitConfiguration()
    /// The remote ACP agents (`[acp]`, `[[acp.agents]]`); none by default, which means the endpoint does not exist.
    public var acp = ACPConfiguration()
    /// The file with the tokens `note62d tokens` manages (only their digests); nil when there is none.
    public var tokenStore: String?

    public init(vaultPath: String) {
        vaults = [VaultConfiguration(name: Self.defaultVaultName, path: vaultPath)]
        defaultVault = Self.defaultVaultName
    }

    public init(vaults: [VaultConfiguration], defaultVault: String? = nil) {
        precondition(!vaults.isEmpty)
        self.vaults = vaults
        self.defaultVault = defaultVault
    }

    /// A vault name is lowercase letters, digits, `-` and `_` (1 to 64, not first a dash): it is a path segment and
    /// must not be read as anything else. The names of fixed addresses are refused.
    public static func validatedVaultName(_ name: String) throws -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-_")
        guard (1...64).contains(name.count), name.allSatisfy(allowed.contains), name.first != "-",
            name.first != "_"
        else {
            throw ConfigurationError(
                "Invalid vault name '\(name)': use 1 to 64 lowercase letters, digits, '-' and '_'.")
        }
        guard !reservedVaultNames.contains(name) else {
            throw ConfigurationError("The vault name '\(name)' is reserved.")
        }
        return name
    }

    /// Reads the file text (nil when there is no file) and applies the environment. The environment wins.
    public static func parse(fileText: String?, environment: [String: String] = [:]) throws -> ServerConfiguration {
        let file: [String: TOMLValue]
        do {
            file = try TOML.parse(fileText ?? "")
        } catch let error as TOMLError {
            throw ConfigurationError("Invalid note62d.toml, \(error)")
        }
        let vault = try section("vault", in: file)
        let server = try section("server", in: file)
        let dav = try section("dav", in: file)
        try reject(unknown: vault, allowed: ["path", "index_dir", "state_dir", "exclude", "allow_init"], in: "[vault]")
        try reject(
            unknown: server,
            allowed: [
                "host", "port", "timezone", "allowed_origins", "trust_forwarded_headers", "public_path", "token_store",
            ],
            in: "[server]")
        try reject(unknown: dav, allowed: ["enabled", "max_request_bytes"], in: "[dav]")
        try reject(
            unknown: file,
            allowed: [
                "vault", "vaults", "server", "dav", "audit", "limits", "tokens", "ical", "monitoring", "rate_limit",
                "acp", "encryption", "uploads",
            ],
            in: "the file")

        func env(_ name: String) -> String? {
            let value = environment["NOTE62D_" + name]
            return value?.isEmpty == false ? value : nil
        }

        let (vaults, defaultVault) = try parseVaults(
            file: file, vault: vault, env: env)
        var result = ServerConfiguration(vaults: vaults, defaultVault: defaultVault)
        result.allowInit =
            try env("ALLOW_INIT").map { try boolean($0, "NOTE62D_ALLOW_INIT") } ?? bool(
                "allow_init", in: vault, "[vault]")
            ?? false
        result.host = try env("HOST") ?? string("host", in: server, "[server]") ?? result.host
        if let text = env("PORT") {
            guard let number = Int(text) else { throw ConfigurationError("NOTE62D_PORT must be a number.") }
            result.port = number
        } else if let number = try int("port", in: server, "[server]") {
            result.port = number
        }
        guard (1...65_535).contains(result.port) else { throw ConfigurationError("The port must be 1 to 65535.") }
        if let name = try env("TIMEZONE") ?? string("timezone", in: server, "[server]") {
            guard let zone = TimeZone(identifier: name) else {
                throw ConfigurationError("Unknown time zone '\(name)'.")
            }
            result.timeZone = zone
        }
        result.allowedOrigins =
            try env("ALLOWED_ORIGINS").map(list) ?? strings("allowed_origins", in: server, "[server]") ?? []

        if let text = env("TRUST_FORWARDED") {
            result.trustForwardedHeaders = try boolean(text, "NOTE62D_TRUST_FORWARDED")
        } else {
            result.trustForwardedHeaders = try bool("trust_forwarded_headers", in: server, "[server]") ?? false
        }
        let publicPath = try env("PUBLIC_PATH") ?? string("public_path", in: server, "[server]") ?? ""
        result.publicPath = try normalizedPublicPath(publicPath)
        try applyDAV(section: dav, env: env, to: &result)

        try applyAudit(file: file, maxBytes: env("AUDIT_MAX_BYTES"), to: &result)
        try applyLimits(
            file: file, writesPerMinute: env("WRITES_PER_MINUTE"), historyBytes: env("HISTORY_MAX_BYTES"), to: &result)

        try applyOperations(file: file, server: server, env: env, to: &result)
        try applyUploads(file: file, to: &result)
        try applyACP(file: file, to: &result)
        try applyEncryption(file: file, env: env, to: &result)
        result.tokens = try tokens(file["tokens"], environment: env("TOKENS"))
        result.feeds = try feeds(file["ical"], environment: env("ICAL_FEEDS"))
        try result.validateVaultReferences()
        try result.validateACPVaults()
        try result.validateSecrets()
        return result
    }

    // MARK: Vaults

    /// The `[vault]` section (or `NOTE62D_VAULT`) and the `[[vaults]]` list, checked as a whole.
    private static func parseVaults(
        file: [String: TOMLValue], vault: [String: TOMLValue], env: (String) -> String?
    ) throws -> ([VaultConfiguration], String?) {
        var vaults: [VaultConfiguration] = []
        var defaultVault: String?
        if let path = try env("VAULT") ?? string("path", in: vault, "[vault]") {
            var single = VaultConfiguration(name: defaultVaultName, path: path)
            single.indexDirectory = try env("INDEX_DIR") ?? string("index_dir", in: vault, "[vault]")
            single.stateDirectory = try env("STATE_DIR") ?? string("state_dir", in: vault, "[vault]")
            single.excludedFolders = try exclusions(
                try env("EXCLUDE").map(list) ?? strings("exclude", in: vault, "[vault]") ?? [])
            vaults.append(single)
            defaultVault = defaultVaultName
        }
        for item in try tables(file["vaults"], "[[vaults]]") {
            try reject(
                unknown: item,
                allowed: [
                    "name", "path", "index_dir", "state_dir", "exclude", "encryption_key_file", "encryption_required",
                    "encryption_header_writes", "allow_init",
                ],
                in: "[[vaults]]")
            guard let name = try string("name", in: item, "[[vaults]]"),
                let path = try string("path", in: item, "[[vaults]]")
            else { throw ConfigurationError("Every [[vaults]] entry needs name and path.") }
            var entry = VaultConfiguration(name: try validatedVaultName(name), path: path)
            entry.indexDirectory = try string("index_dir", in: item, "[[vaults]]")
            entry.stateDirectory = try string("state_dir", in: item, "[[vaults]]")
            entry.encryptionKeyFile = try string("encryption_key_file", in: item, "[[vaults]]")
            entry.encryptionRequired = try bool("encryption_required", in: item, "[[vaults]]") ?? false
            entry.encryptionHeaderWrites = try bool("encryption_header_writes", in: item, "[[vaults]]") ?? true
            entry.excludedFolders = try exclusions(try strings("exclude", in: item, "[[vaults]]") ?? [])
            entry.allowInit = try bool("allow_init", in: item, "[[vaults]]") ?? false
            vaults.append(entry)
        }
        guard !vaults.isEmpty else {
            throw ConfigurationError(
                "The vault is not set: use [vault] path (or [[vaults]]) in note62d.toml or NOTE62D_VAULT.")
        }
        var seenNames = Set<String>()
        var seenPaths = Set<String>()
        var seenIndexes = Set<String>()
        for entry in vaults {
            guard seenNames.insert(entry.name).inserted else {
                throw ConfigurationError("Two vaults are named '\(entry.name)'.")
            }
            let path = URL(fileURLWithPath: entry.path).standardizedFileURL.path
            guard seenPaths.insert(path).inserted else {
                throw ConfigurationError("Two vaults have the same path (\(entry.name)).")
            }
            if vaults.count > 1, let index = entry.indexDirectory {
                guard seenIndexes.insert(URL(fileURLWithPath: index).standardizedFileURL.path).inserted else {
                    throw ConfigurationError("Two vaults have the same index_dir (\(entry.name)).")
                }
            }
        }
        return (vaults, defaultVault)
    }

    /// A folder like `./Private` would be accepted and never match: an exclusion that does not work is an error.
    private static func exclusions(_ folders: [String]) throws -> [String] {
        do {
            return try folders.map(NoteAccess.validatedExclusion)
        } catch let error as ToolError {
            throw ConfigurationError(error.message)
        }
    }

    private static func normalizedPublicPath(_ text: String) throws -> String {
        guard let parts = plainSegments(of: text) else {
            throw ConfigurationError("public_path must be a plain path such as /notes (letters, digits, - _ . ~).")
        }
        return parts.isEmpty ? "" : "/" + parts.joined(separator: "/")
    }

    /// The segments of a path made only of safe characters (letters, digits, `-`, `_`, `.`, `~`; not `.` or `..`),
    /// or nil: a prefix ends up in addresses, so nothing that could change their meaning (`?`, `#`, `%`, `:`) may be in it.
    static func plainSegments(of path: String) -> [String]? {
        let safe = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.~")
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.allSatisfy({ $0 != "." && $0 != ".." && $0.allSatisfy(safe.contains) }) else { return nil }
        return parts
    }

    /// With several vaults a token and a feed must say which vault they belong to: a secret that opened every
    /// vault by default would be one mistake away from reading the wrong one.
    private mutating func validateVaultReferences() throws {
        let names = Set(vaults.map(\.name))
        for token in tokens {
            if let listed = token.vaults {
                guard !listed.isEmpty else {
                    throw ConfigurationError("Token '\(token.name)' has an empty vaults list.")
                }
                if let unknown = listed.first(where: { !names.contains($0) }) {
                    throw ConfigurationError("Token '\(token.name)' names the unknown vault '\(unknown)'.")
                }
            } else if vaults.count > 1 {
                throw ConfigurationError("Token '\(token.name)' needs vaults = [...]: there is more than one vault.")
            }
        }
        for index in feeds.indices {
            if let name = feeds[index].vault {
                guard names.contains(name) else {
                    throw ConfigurationError("Feed '\(feeds[index].name)' names the unknown vault '\(name)'.")
                }
            } else if vaults.count > 1 {
                throw ConfigurationError(
                    "Feed '\(feeds[index].name)' needs vault = \"...\": there is more than one vault.")
            } else {
                feeds[index].vault = vaults[0].name
            }
        }
    }

    // MARK: Typed access

    static func section(_ key: String, in table: [String: TOMLValue]) throws -> [String: TOMLValue] {
        guard let value = table[key] else { return [:] }
        guard let section = value.tableValue else { throw ConfigurationError("[\(key)] must be a table.") }
        return section
    }

    static func tables(_ value: TOMLValue?, _ place: String) throws -> [[String: TOMLValue]] {
        guard let value else { return [] }
        guard let items = value.arrayValue else { throw ConfigurationError("\(place) must be a list of tables.") }
        return try items.map { item in
            guard let table = item.tableValue else { throw ConfigurationError("\(place) must be a list of tables.") }
            return table
        }
    }

    static func reject(unknown table: [String: TOMLValue], allowed: Set<String>, in place: String) throws {
        if let key = table.keys.sorted().first(where: { !allowed.contains($0) }) {
            throw ConfigurationError("Unknown setting '\(key)' in \(place).")
        }
    }

    static func string(_ key: String, in table: [String: TOMLValue], _ place: String) throws -> String? {
        guard let value = table[key] else { return nil }
        guard let text = value.stringValue else { throw ConfigurationError("\(key) in \(place) must be a string.") }
        return text
    }

    static func int(_ key: String, in table: [String: TOMLValue], _ place: String) throws -> Int? {
        guard let value = table[key] else { return nil }
        guard let number = value.intValue else { throw ConfigurationError("\(key) in \(place) must be a number.") }
        return number
    }

    static func bool(_ key: String, in table: [String: TOMLValue], _ place: String) throws -> Bool? {
        guard let value = table[key] else { return nil }
        guard let flag = value.boolValue else { throw ConfigurationError("\(key) in \(place) must be true or false.") }
        return flag
    }

    static func strings(_ key: String, in table: [String: TOMLValue], _ place: String) throws -> [String]? {
        guard let value = table[key] else { return nil }
        guard let items = value.arrayValue, items.allSatisfy({ $0.stringValue != nil }) else {
            throw ConfigurationError("\(key) in \(place) must be a list of strings.")
        }
        return items.compactMap(\.stringValue)
    }

    static func boolean(_ text: String, _ name: String) throws -> Bool {
        switch text.lowercased() {
        case "1", "true", "yes": return true
        case "0", "false", "no": return false
        default: throw ConfigurationError("\(name) must be true or false.")
        }
    }

    static func list(_ text: String) throws -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
