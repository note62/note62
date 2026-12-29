import Foundation

extension ServerConfiguration {
    // MARK: Tokens and feeds

    static func tokens(_ value: TOMLValue?, environment: String?) throws -> [AccessToken] {
        var result: [AccessToken] = []
        for item in try tables(value, "[[tokens]]") {
            try reject(unknown: item, allowed: ["name", "token", "permission", "vaults", "scopes"], in: "[[tokens]]")
            guard let name = try string("name", in: item, "[[tokens]]"),
                let secret = try string("token", in: item, "[[tokens]]")
            else { throw ConfigurationError("Every [[tokens]] entry needs name and token.") }
            let permission = try string("permission", in: item, "[[tokens]]") ?? "read"
            let (level, mode) = try parsePermission(permission, name)
            let granted = try scopes(try strings("scopes", in: item, "[[tokens]]"), name)
            try rejectProposalsWithDAV(mode, granted, name)
            result.append(
                AccessToken(
                    name: name, secret: secret, permission: level,
                    vaults: try strings("vaults", in: item, "[[tokens]]"), scopes: granted, writeMode: mode))
        }
        for entry in try environment.map(list) ?? [] {
            let parts = entry.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, !parts[0].isEmpty else {
                throw ConfigurationError("NOTE62D_TOKENS entries are name:read|write|propose:secret.")
            }
            // `name@vault1+vault2#mcp+dav`: the vaults and the scopes of the token (both optional).
            let scopeSplit = parts[0].split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            let owner = scopeSplit[0].split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false).map(
                String.init)
            let vaults =
                owner.count == 2
                ? owner[1].split(separator: "+", omittingEmptySubsequences: false).map(String.init) : nil
            let listed =
                scopeSplit.count == 2
                ? scopeSplit[1].split(separator: "+", omittingEmptySubsequences: false).map(String.init) : nil
            guard !owner[0].isEmpty, vaults?.contains("") != true, listed?.contains("") != true else {
                throw ConfigurationError(
                    "NOTE62D_TOKENS entries are name[@vault+vault][#scope+scope]:read|write:secret.")
            }
            let (level, mode) = try parsePermission(parts[1], owner[0])
            let granted = try scopes(listed, owner[0])
            try rejectProposalsWithDAV(mode, granted, owner[0])
            result.append(
                AccessToken(
                    name: owner[0], secret: parts[2], permission: level, vaults: vaults, scopes: granted,
                    writeMode: mode))
        }
        return result
    }

    static func scopes(_ names: [String]?, _ token: String) throws -> Set<AccessToken.Scope> {
        guard let names else { return [.mcp] }
        guard !names.isEmpty else { throw ConfigurationError("Token '\(token)' has an empty scopes list.") }
        var result = Set<AccessToken.Scope>()
        for name in names {
            guard let scope = AccessToken.Scope(rawValue: name) else {
                throw ConfigurationError("Token '\(token)': unknown scope '\(name)' (use mcp, dav or acp).")
            }
            guard scope != .upload else {
                throw ConfigurationError("Token '\(token)': an upload key is made with 'note62d tokens add' only.")
            }
            result.insert(scope)
        }
        return result
    }

    /// A list of tags of a feed: not empty, no empty or invalid tag (`#` is optional; no spaces).
    private static func tagList(_ key: String, in item: [String: TOMLValue], feed: String) throws -> [String] {
        guard let list = try strings(key, in: item, "[[ical.feeds]]") else { return [] }
        guard !list.isEmpty else { throw ConfigurationError("Feed '\(feed)': \(key) must not be empty.") }
        for entry in list {
            let bare = entry.hasPrefix("#") ? String(entry.dropFirst()) : entry
            guard !bare.isEmpty, !bare.contains(where: { $0.isWhitespace || $0 == "#" }) else {
                throw ConfigurationError("Feed '\(feed)': '\(entry)' in \(key) is not a tag.")
            }
        }
        return list
    }

    static func feeds(_ value: TOMLValue?, environment: String?) throws -> [CalendarFeed] {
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
                allowed: [
                    "name", "token", "vault", "folder", "tag", "event_minutes", "alarm_minutes", "completed_days",
                    "basic_auth", "all_day", "tags", "exclude_tags",
                ],
                in: "[[ical.feeds]]")
            guard let name = try string("name", in: item, "[[ical.feeds]]"),
                let secret = try string("token", in: item, "[[ical.feeds]]")
            else { throw ConfigurationError("Every [[ical.feeds]] entry needs name and token.") }
            var feed = CalendarFeed(name: name, secret: secret)
            feed.vault = try string("vault", in: item, "[[ical.feeds]]")
            feed.folder = try string("folder", in: item, "[[ical.feeds]]")
            feed.tag = try string("tag", in: item, "[[ical.feeds]]")
            feed.tags = try tagList("tags", in: item, feed: name)
            feed.excludeTags = try tagList("exclude_tags", in: item, feed: name)
            if feed.tag != nil, item["tags"] != nil {
                throw ConfigurationError("Feed '\(name)': set either tag or tags, not both.")
            }
            if let minutes = try int("event_minutes", in: item, "[[ical.feeds]]") {
                guard (1...1440).contains(minutes) else {
                    throw ConfigurationError("Feed '\(name)': event_minutes must be 1 to 1440.")
                }
                feed.eventMinutes = minutes
            }
            feed.alarmMinutesBefore = try int("alarm_minutes", in: item, "[[ical.feeds]]")
            feed.completedDays = try int("completed_days", in: item, "[[ical.feeds]]")
            feed.basicAuth = try bool("basic_auth", in: item, "[[ical.feeds]]") ?? false
            feed.allDay = try bool("all_day", in: item, "[[ical.feeds]]") ?? false
            if feed.basicAuth {
                let safe = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.~")
                guard !name.isEmpty, name != ".", name != "..", name.allSatisfy(safe.contains) else {
                    throw ConfigurationError(
                        "Feed '\(name)': with basic_auth the name is in the address, use letters, digits and - _ . ~.")
                }
            }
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

    /// Names are unique, secrets are long enough (a digest is not measured, its secret was), not a placeholder and not
    /// shared (a calendar URL must not be an MCP token as well; a plain secret and the digest of it are one secret).
    func validateSecrets() throws {
        var names = Set<String>()
        var secrets = Set<String>()
        func check(_ kind: String, _ name: String, _ secret: String) throws {
            guard names.insert(kind + ":" + name).inserted else {
                throw ConfigurationError("Two \(kind)s are named '\(name)'.")
            }
            if secret.hasPrefix(SecretDigest.prefix) {
                guard SecretDigest.isDigest(secret) else {
                    throw ConfigurationError(
                        "The \(kind) '\(name)' starts with sha256: but is not a digest (sha256: and 64 lowercase hex digits)."
                    )
                }
            } else {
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
            }
            guard secrets.insert(SecretDigest.canonical(secret)).inserted else {
                throw ConfigurationError("The \(kind) '\(name)' has the same secret as another token or feed.")
            }
        }
        for token in tokens { try check("token", token.name, token.secret) }
        for feed in feeds { try check("feed", feed.name, feed.secret) }
        if let token = monitoring.token { try check("monitoring token", "metrics", token) }
    }
}
