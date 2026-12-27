import Foundation

/// A token kept in the token store (`[server] token_store`): only the digest of its secret, never the secret.
public struct StoredToken: Codable, Equatable, Sendable {
    public var name: String
    public var digest: String
    public var permission: String
    public var vaults: [String]
    public var scopes: [String]
    public var created: Date
    /// When the token was revoked; a revoked token stays in the file (its name stays taken) and opens nothing.
    public var revoked: Date?
    /// Of an upload key: the folder it adds to, and whether it makes a note for each file.
    public var folder: String?
    public var note: Bool?
}

private struct TokenStoreFile: Codable {
    var version = 1
    var tokens: [StoredToken] = []
}

/// The file with the tokens that `note62d tokens` manages (docs/13, "Tokeny"). It is written whole, to a temporary
/// file that is renamed over the old one, with the rights `0600`, so a running server never reads half of it.
public struct TokenStore: Sendable {
    public let url: URL

    public init(path: String) {
        url = URL(fileURLWithPath: path)
    }

    public var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

    /// What the file says now; a missing file holds no tokens.
    public func load() throws -> [StoredToken] {
        guard exists else { return [] }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let file = try decoder.decode(TokenStoreFile.self, from: data)
        guard file.version == 1 else {
            throw ConfigurationError("The token store has the version \(file.version), this note62d reads 1.")
        }
        return file.tokens
    }

    public func save(_ tokens: [StoredToken]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(TokenStoreFile(tokens: tokens))
        try SecretFile.write(data, to: url, replacing: true)
    }

    /// Runs a change of the store (read, change, write) under a lock, so that two of them never lose one another.
    func locked<T>(_ body: () throws -> T) throws -> T {
        try SecretFile.withLock(url.appendingPathExtension("lock"), body)
    }

    /// Removes the temporary files that a crash left next to the store (of the store or of the first secret).
    public func removeOrphans(now: Date = Date()) {
        SecretFile.removeOrphans(
            in: url.deletingLastPathComponent(), targets: [url.lastPathComponent, "first-token.txt"], now: now)
    }

    /// Where the secret of the first token is left (next to the store); nil when it is not there.
    public var firstTokenFile: URL? {
        let file = url.deletingLastPathComponent().appendingPathComponent("first-token.txt")
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }
}

/// What `note62d tokens add` is asked to make.
public struct NewToken: Sendable {
    public var name: String
    public var permission: String
    public var vaults: [String]
    public var scopes: [String]
    public var folder: String?
    public var note: Bool

    public init(
        name: String, permission: String = "read", vaults: [String] = [], scopes: [String] = [],
        folder: String? = nil, note: Bool = false
    ) {
        self.folder = folder
        self.note = note
        self.name = name
        self.permission = permission
        self.vaults = vaults
        self.scopes = scopes
    }
}

/// What `note62d tokens` does to the store; the checks are the ones of the configuration file.
public enum TokenCommands {
    /// Makes a token and returns its secret, which is shown once and kept nowhere.
    public static func add(
        _ request: NewToken, store: TokenStore, configuration: ServerConfiguration, now: Date = Date()
    ) throws -> String {
        try store.locked {
            var tokens = try store.load()
            let (token, secret) = try prepare(request, existing: tokens, configuration: configuration, now: now)
            tokens.append(token)
            try store.save(tokens)
            return secret
        }
    }

    /// The checks of the configuration applied to a new token, and its secret and the record with the digest.
    private static func prepare(
        _ request: NewToken, existing: [StoredToken], configuration: ServerConfiguration, now: Date
    ) throws -> (StoredToken, String) {
        let (name, permission, vaults, scopes) = (request.name, request.permission, request.vaults, request.scopes)
        guard !name.isEmpty, !name.contains(where: { $0.isWhitespace || $0 == ":" || $0 == "," }) else {
            throw ConfigurationError("The token name must not be empty or contain spaces, ':' or ','.")
        }
        let (_, mode) = try ServerConfiguration.parsePermission(permission, name)
        let names = Set(configuration.vaults.map(\.name))
        let chosen = vaults.isEmpty && configuration.vaults.count == 1 ? [configuration.vaults[0].name] : vaults
        guard !chosen.isEmpty else {
            throw ConfigurationError("Name the vaults of the token (--vault <name>): there is more than one vault.")
        }
        if let unknown = chosen.first(where: { !names.contains($0) }) {
            throw ConfigurationError("The vault '\(unknown)' does not exist.")
        }
        let granted = Set(
            try (scopes.isEmpty ? ["mcp"] : scopes).map { text -> AccessToken.Scope in
                guard let scope = AccessToken.Scope(rawValue: text) else {
                    throw ConfigurationError("Unknown scope '\(text)' (use mcp, dav, acp or upload).")
                }
                return scope
            })
        try ServerConfiguration.rejectProposalsWithDAV(mode, granted, name)
        let folder = try uploadFolder(request, granted, vaults: chosen, configuration: configuration)
        let taken =
            Set(existing.map(\.name)).union(configuration.tokens.map(\.name)).union(configuration.feeds.map(\.name))
        guard !taken.contains(name) else { throw ConfigurationError("A token or feed named '\(name)' exists already.") }
        let secret = SecretDigest.generate()
        let token = StoredToken(
            name: name, digest: SecretDigest.digest(of: secret), permission: permission, vaults: chosen,
            scopes: granted.map(\.rawValue).sorted(), created: now, revoked: nil, folder: folder,
            note: folder == nil ? nil : request.note)
        return (token, secret)
    }

    /// The folder of an upload key, checked; nil for every other token.
    private static func uploadFolder(
        _ request: NewToken, _ scopes: Set<AccessToken.Scope>, vaults: [String], configuration: ServerConfiguration
    ) throws -> String? {
        guard scopes.contains(.upload) else {
            guard request.folder == nil, !request.note else {
                throw ConfigurationError("--folder and --note are for upload keys (--scope upload).")
            }
            return nil
        }
        guard scopes == [.upload], request.permission == "read", vaults.count == 1 else {
            throw ConfigurationError("An upload key has the upload scope only, no --permission and one vault.")
        }
        let parts = (request.folder ?? "").split(separator: "/").map(String.init)
        guard !parts.isEmpty, !parts.contains(where: { $0.hasPrefix(".") }),
            let vault = configuration.vaults.first(where: { $0.name == vaults[0] })
        else {
            throw ConfigurationError("An upload key needs --folder, a folder of the vault (not a hidden one).")
        }
        let folder = parts.joined(separator: "/")
        var isDirectory: ObjCBool = false
        let path = URL(fileURLWithPath: vault.path, isDirectory: true).appendingPathComponent(folder).path
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ConfigurationError("The folder '\(folder)' does not exist in the vault.")
        }
        return folder
    }

    /// The first start: when the token store is named, does not exist yet and nothing else can open the server (no
    /// tokens and no feeds in the configuration), makes the token `first` (read, MCP, every vault) and writes its secret
    /// to `first-token.txt` next to the store, with the rights `0600` from the start. The secret is in no log and in no
    /// other place; the owner reads it, uses it and deletes the file. An existing `first-token.txt` is never
    /// overwritten (the start stops, so a secret nobody read is not lost). The file is written before the store, and
    /// removed again when the store cannot be written, so a failure never leaves a server nobody can open.
    /// Returns the file, or nil when nothing was made.
    public static func createFirstToken(store: TokenStore, configuration: ServerConfiguration) throws -> URL? {
        guard !store.exists, configuration.tokens.isEmpty, configuration.feeds.isEmpty else { return nil }
        return try store.locked {
            guard !store.exists else { return nil }
            let request = NewToken(
                name: "first", permission: "read", vaults: configuration.vaults.map(\.name), scopes: ["mcp"])
            let (token, secret) = try prepare(request, existing: [], configuration: configuration, now: Date())
            let file = store.url.deletingLastPathComponent().appendingPathComponent("first-token.txt")
            if FileManager.default.fileExists(atPath: file.path) {
                throw ConfigurationError(
                    "\(file.path) exists already and holds a secret nobody may have read: read it, keep it safe and "
                        + "delete the file, then start again (it is never overwritten).")
            }
            try SecretFile.write(Data((secret + "\n").utf8), to: file, replacing: false)
            do {
                try store.save([token])
            } catch {
                try? FileManager.default.removeItem(at: file)
                throw error
            }
            return file
        }
    }

    /// Revokes a token of the store (it stays in the file, marked). A token of `note62d.toml` is changed there.
    public static func revoke(name: String, store: TokenStore, now: Date = Date()) throws {
        try store.locked {
            var tokens = try store.load()
            guard let index = tokens.firstIndex(where: { $0.name == name }) else {
                throw ConfigurationError(
                    "No token '\(name)' in the token store (tokens of note62d.toml are changed there).")
            }
            guard tokens[index].revoked == nil else {
                throw ConfigurationError("The token '\(name)' is revoked already.")
            }
            tokens[index].revoked = now
            try store.save(tokens)
        }
    }

    /// One line per token, no secrets and no digests.
    public static func list(store: TokenStore?, configuration: ServerConfiguration) throws -> [String] {
        var lines: [String] = []
        for token in configuration.tokens {
            lines.append(
                format([
                    token.name, "config", describe(token), "vaults=\(token.vaults?.joined(separator: ",") ?? "all")",
                    "scopes=\(token.scopes.map(\.rawValue).sorted().joined(separator: ","))", "active",
                ]))
        }
        for token in try store?.load() ?? [] {
            let status = token.revoked.map { "revoked \($0.ISO8601Format())" } ?? "active"
            lines.append(
                format([
                    token.name, "store", token.folder == nil ? token.permission : "add",
                    "vaults=\(token.vaults.joined(separator: ","))",
                    "scopes=\(token.scopes.joined(separator: ","))" + (token.folder.map { " folder=\($0)" } ?? ""),
                    status,
                ]))
        }
        return lines
    }

    private static func describe(_ token: AccessToken) -> String {
        token.writeMode == .proposals ? "propose" : token.permission.rawValue
    }

    private static func format(_ fields: [String]) -> String {
        fields.joined(separator: "\t")
    }
}

/// The tokens the server accepts: the ones of the configuration and the ones of the token store. The store is read
/// again when the file changes (looked at most once a second), so `note62d tokens revoke` works at once without a
/// restart. A store that cannot be read opens nothing (fail closed) until it is mended.
final class TokenRegistry: @unchecked Sendable {
    private struct Signature: Equatable {
        var modified: Date?
        var size: Int?
    }

    private let lock = NSLock()
    private let configuration: ServerConfiguration
    private let configured: [AccessToken]
    private let store: TokenStore?
    private let vaultNames: Set<String>
    private let reserved: Set<String>
    private let interval: TimeInterval
    private let log: @Sendable (String) -> Void
    private var fromStore: [AccessToken] = []
    private var signature: Signature?
    private var lastCheck = Date.distantPast
    private var loaded = false

    /// - Throws: ``ConfigurationError`` when the store is unreadable or names something that does not exist, so the
    ///   server does not start with tokens it cannot place.
    init(
        configuration: ServerConfiguration, interval: TimeInterval = 1, log: @escaping @Sendable (String) -> Void
    ) throws {
        self.configuration = configuration
        configured = configuration.tokens
        store = configuration.tokenStore.map(TokenStore.init(path:))
        vaultNames = Set(configuration.vaults.map(\.name))
        reserved = Set(configuration.tokens.map(\.name)).union(configuration.feeds.map(\.name))
        self.interval = interval
        self.log = log
        if let store {
            let stored = try Self.read(store, signature: &signature)
            let (tokens, problems) = Self.validated(
                stored, configuration: configuration, reserved: reserved, vaultNames: vaultNames)
            if let problem = problems.first { throw ConfigurationError("Token store: \(problem)") }
            fromStore = tokens
            loaded = true
        }
    }

    /// Every token that opens anything now.
    func all() -> [AccessToken] {
        configured + refreshed()
    }

    /// The tokens of one vault that may be used for a scope.
    func tokens(vault: String, scope: AccessToken.Scope) -> [AccessToken] {
        all().filter { $0.opens(vault) && $0.scopes.contains(scope) }
    }

    private func refreshed(now: Date = Date()) -> [AccessToken] {
        guard let store else { return [] }
        lock.lock()
        defer { lock.unlock() }
        guard now.timeIntervalSince(lastCheck) >= interval else {
            return fromStore
        }
        lastCheck = now
        var current = signature
        do {
            let stored = try Self.read(store, signature: &current)
            guard current != signature || !loaded else { return fromStore }
            signature = current
            let (tokens, problems) = Self.validated(
                stored, configuration: configuration, reserved: reserved, vaultNames: vaultNames)
            for problem in problems { log("token store: \(problem)") }
            fromStore = tokens
            loaded = true
        } catch {
            if current != signature || loaded {
                log("the token store cannot be read, its tokens open nothing until it is mended: \(error)")
            }
            signature = current
            loaded = false
            fromStore = []
        }
        return fromStore
    }

    private static func read(_ store: TokenStore, signature: inout Signature?) throws -> [StoredToken] {
        let attributes = try? FileManager.default.attributesOfItem(atPath: store.url.path)
        signature = Signature(
            modified: attributes?[.modificationDate] as? Date, size: (attributes?[.size] as? NSNumber)?.intValue)
        do {
            return try store.load()
        } catch let error as ConfigurationError {
            throw error
        } catch {
            throw ConfigurationError("The token store is not valid: \(error)")
        }
    }

    /// The usable tokens of the store, and what is wrong with the others (name taken, unknown vault, bad digest).
    static func validated(
        _ stored: [StoredToken], configuration: ServerConfiguration, reserved: Set<String>, vaultNames: Set<String>
    ) -> ([AccessToken], [String]) {
        var tokens: [AccessToken] = []
        var problems: [String] = []
        var names = reserved
        var digests = Set(configuration.tokens.map { SecretDigest.canonical($0.secret) })
        digests.formUnion(configuration.feeds.map { SecretDigest.canonical($0.secret) })
        for token in stored {
            guard names.insert(token.name).inserted else {
                problems.append("the name '\(token.name)' is used twice")
                continue
            }
            guard SecretDigest.isDigest(token.digest) else {
                problems.append("the token '\(token.name)' has no valid digest")
                continue
            }
            guard digests.insert(token.digest).inserted else {
                problems.append("the token '\(token.name)' has the same secret as another token")
                continue
            }
            if token.revoked != nil { continue }
            guard !token.vaults.isEmpty, token.vaults.allSatisfy(vaultNames.contains) else {
                problems.append("the token '\(token.name)' names a vault that does not exist")
                continue
            }
            guard let (level, mode) = try? ServerConfiguration.parsePermission(token.permission, token.name) else {
                problems.append("the token '\(token.name)' has an unknown permission")
                continue
            }
            let scopes = token.scopes.compactMap(AccessToken.Scope.init(rawValue:))
            guard !scopes.isEmpty, scopes.count == token.scopes.count else {
                problems.append("the token '\(token.name)' has unknown scopes")
                continue
            }
            if mode == .proposals && scopes.contains(.dav) {
                problems.append("the token '\(token.name)' may only propose and cannot have the dav scope")
                continue
            }
            if mode == .proposals && scopes.contains(.acp) {
                problems.append("the token '\(token.name)' may only propose and cannot have the acp scope")
                continue
            }
            if scopes.contains(.upload), scopes != [.upload] || token.folder == nil || token.vaults.count != 1 {
                problems.append("the upload key '\(token.name)' needs one vault, a folder and no other scope")
                continue
            }
            tokens.append(
                AccessToken(
                    name: token.name, secret: token.digest, permission: level, vaults: token.vaults,
                    scopes: Set(scopes), writeMode: mode, uploadFolder: token.folder,
                    uploadNote: token.note ?? false))
        }
        return (tokens, problems)
    }
}
