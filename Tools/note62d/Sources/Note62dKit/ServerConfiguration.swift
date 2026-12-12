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

    public init(name: String, secret: String, permission: Permission) {
        self.name = name
        self.secret = secret
        self.permission = permission
    }
}

/// One channel of the iCal feed (docs/13, "iCal export úkolů"). Its token is in the URL and gives access to
/// this feed only, never to the MCP endpoint.
public struct CalendarFeed: Sendable, Equatable {
    public var name: String
    public var secret: String
    public var folder: String?
    public var tag: String?
    public var eventMinutes = 15
    public var alarmMinutesBefore: Int?
    public var completedDays: Int?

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

    public var vaultPath: String
    public var indexDirectory: String?
    public var excludedFolders: [String] = []
    public var allowInit = false
    public var host = "127.0.0.1"
    public var port = ServerConfiguration.defaultPort
    public var timeZone = TimeZone(identifier: "UTC") ?? .gmt
    public var allowedOrigins: [String] = []
    public var tokens: [AccessToken] = []
    public var feeds: [CalendarFeed] = []

    public init(vaultPath: String) {
        self.vaultPath = vaultPath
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
        try reject(unknown: vault, allowed: ["path", "index_dir", "exclude", "allow_init"], in: "[vault]")
        try reject(
            unknown: server, allowed: ["host", "port", "timezone", "allowed_origins"], in: "[server]")
        try reject(unknown: file, allowed: ["vault", "server", "tokens", "ical"], in: "the file")

        func env(_ name: String) -> String? {
            let value = environment["NOTE62D_" + name]
            return value?.isEmpty == false ? value : nil
        }

        guard let path = try env("VAULT") ?? string("path", in: vault, "[vault]") else {
            throw ConfigurationError("The vault is not set: use [vault] path in note62d.toml or NOTE62D_VAULT.")
        }
        var result = ServerConfiguration(vaultPath: path)
        result.indexDirectory = try env("INDEX_DIR") ?? string("index_dir", in: vault, "[vault]")
        let exclusions = try env("EXCLUDE").map(list) ?? strings("exclude", in: vault, "[vault]") ?? []
        // A folder like `./Private` would be accepted and never match: an exclusion that does not work is an error.
        do {
            result.excludedFolders = try exclusions.map(NoteAccess.validatedExclusion)
        } catch let error as ToolError {
            throw ConfigurationError(error.message)
        }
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

        result.tokens = try tokens(file["tokens"], environment: env("TOKENS"))
        result.feeds = try feeds(file["ical"], environment: env("ICAL_FEEDS"))
        try result.validateSecrets()
        return result
    }

    // MARK: Tokens and feeds

    private static func tokens(_ value: TOMLValue?, environment: String?) throws -> [AccessToken] {
        var result: [AccessToken] = []
        for item in try tables(value, "[[tokens]]") {
            try reject(unknown: item, allowed: ["name", "token", "permission"], in: "[[tokens]]")
            guard let name = try string("name", in: item, "[[tokens]]"),
                let secret = try string("token", in: item, "[[tokens]]")
            else { throw ConfigurationError("Every [[tokens]] entry needs name and token.") }
            let permission = try string("permission", in: item, "[[tokens]]") ?? "read"
            result.append(AccessToken(name: name, secret: secret, permission: try parsePermission(permission, name)))
        }
        for entry in try environment.map(list) ?? [] {
            let parts = entry.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, !parts[0].isEmpty else {
                throw ConfigurationError("NOTE62D_TOKENS entries are name:read|write:secret.")
            }
            result.append(
                AccessToken(name: parts[0], secret: parts[2], permission: try parsePermission(parts[1], parts[0])))
        }
        return result
    }

    private static func parsePermission(_ text: String, _ name: String) throws -> Permission {
        guard let permission = Permission(rawValue: text) else {
            throw ConfigurationError("Token '\(name)': permission must be read or write, not '\(text)'.")
        }
        return permission
    }

    private static func feeds(_ value: TOMLValue?, environment: String?) throws -> [CalendarFeed] {
        var result: [CalendarFeed] = []
        let section =
            try value.map { value -> [String: TOMLValue] in
                guard let table = value.tableValue else { throw ConfigurationError("[ical] must be a table.") }
                return table
            } ?? [:]
        try reject(unknown: section, allowed: ["feeds"], in: "[ical]")
        for item in try tables(section["feeds"], "[[ical.feeds]]") {
            try reject(
                unknown: item,
                allowed: ["name", "token", "folder", "tag", "event_minutes", "alarm_minutes", "completed_days"],
                in: "[[ical.feeds]]")
            guard let name = try string("name", in: item, "[[ical.feeds]]"),
                let secret = try string("token", in: item, "[[ical.feeds]]")
            else { throw ConfigurationError("Every [[ical.feeds]] entry needs name and token.") }
            var feed = CalendarFeed(name: name, secret: secret)
            feed.folder = try string("folder", in: item, "[[ical.feeds]]")
            feed.tag = try string("tag", in: item, "[[ical.feeds]]")
            if let minutes = try int("event_minutes", in: item, "[[ical.feeds]]") {
                guard (1...1440).contains(minutes) else {
                    throw ConfigurationError("Feed '\(name)': event_minutes must be 1 to 1440.")
                }
                feed.eventMinutes = minutes
            }
            feed.alarmMinutesBefore = try int("alarm_minutes", in: item, "[[ical.feeds]]")
            feed.completedDays = try int("completed_days", in: item, "[[ical.feeds]]")
            result.append(feed)
        }
        for entry in try environment.map(list) ?? [] {
            let parts = entry.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, !parts[0].isEmpty else {
                throw ConfigurationError("NOTE62D_ICAL_FEEDS entries are name:secret.")
            }
            result.append(CalendarFeed(name: parts[0], secret: parts[1]))
        }
        return result
    }

    /// Names are unique, secrets are long enough, not a placeholder and not shared (a calendar URL must not be
    /// an MCP token as well).
    private func validateSecrets() throws {
        var names = Set<String>()
        var secrets = Set<String>()
        func check(_ kind: String, _ name: String, _ secret: String) throws {
            guard names.insert(kind + ":" + name).inserted else {
                throw ConfigurationError("Two \(kind)s are named '\(name)'.")
            }
            guard secret.count >= Self.minimumTokenLength else {
                throw ConfigurationError(
                    "The \(kind) '\(name)' is too short: use at least \(Self.minimumTokenLength) characters "
                        + "(for example the output of `openssl rand -hex 24`).")
            }
            guard !secret.lowercased().hasPrefix("change-me") else {
                throw ConfigurationError("The \(kind) '\(name)' is still the placeholder from the example.")
            }
            guard !secret.contains(where: { $0 == "/" || $0.isWhitespace }) else {
                throw ConfigurationError("The \(kind) '\(name)' must not contain '/' or spaces.")
            }
            guard secrets.insert(secret).inserted else {
                throw ConfigurationError("The \(kind) '\(name)' has the same secret as another token or feed.")
            }
        }
        for token in tokens { try check("token", token.name, token.secret) }
        for feed in feeds { try check("feed", feed.name, feed.secret) }
    }

    // MARK: Typed access

    private static func section(_ key: String, in table: [String: TOMLValue]) throws -> [String: TOMLValue] {
        guard let value = table[key] else { return [:] }
        guard let section = value.tableValue else { throw ConfigurationError("[\(key)] must be a table.") }
        return section
    }

    private static func tables(_ value: TOMLValue?, _ place: String) throws -> [[String: TOMLValue]] {
        guard let value else { return [] }
        guard let items = value.arrayValue else { throw ConfigurationError("\(place) must be a list of tables.") }
        return try items.map { item in
            guard let table = item.tableValue else { throw ConfigurationError("\(place) must be a list of tables.") }
            return table
        }
    }

    private static func reject(unknown table: [String: TOMLValue], allowed: Set<String>, in place: String) throws {
        if let key = table.keys.sorted().first(where: { !allowed.contains($0) }) {
            throw ConfigurationError("Unknown setting '\(key)' in \(place).")
        }
    }

    private static func string(_ key: String, in table: [String: TOMLValue], _ place: String) throws -> String? {
        guard let value = table[key] else { return nil }
        guard let text = value.stringValue else { throw ConfigurationError("\(key) in \(place) must be a string.") }
        return text
    }

    private static func int(_ key: String, in table: [String: TOMLValue], _ place: String) throws -> Int? {
        guard let value = table[key] else { return nil }
        guard let number = value.intValue else { throw ConfigurationError("\(key) in \(place) must be a number.") }
        return number
    }

    private static func bool(_ key: String, in table: [String: TOMLValue], _ place: String) throws -> Bool? {
        guard let value = table[key] else { return nil }
        guard let flag = value.boolValue else { throw ConfigurationError("\(key) in \(place) must be true or false.") }
        return flag
    }

    private static func strings(_ key: String, in table: [String: TOMLValue], _ place: String) throws -> [String]? {
        guard let value = table[key] else { return nil }
        guard let items = value.arrayValue, items.allSatisfy({ $0.stringValue != nil }) else {
            throw ConfigurationError("\(key) in \(place) must be a list of strings.")
        }
        return items.compactMap(\.stringValue)
    }

    private static func boolean(_ text: String, _ name: String) throws -> Bool {
        switch text.lowercased() {
        case "1", "true", "yes": return true
        case "0", "false", "no": return false
        default: throw ConfigurationError("\(name) must be true or false.")
        }
    }

    private static func list(_ text: String) throws -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
