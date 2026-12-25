import Foundation
import SyncKit

/// Which kind of server a vault synchronizes with (`docs/06-sync.md`).
public enum SyncAdapterKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case webDAV
    case s3

    public var id: String { rawValue }
}

/// How well the server protects against concurrent writes, as the capability probe measured it.
public enum SyncProtection: String, Codable, Sendable, Equatable {
    case full
    case partial
    case none
}

/// The synchronization account of one vault: where the files go. It holds no secret (the user name, the password,
/// the access key and the secret key live in the Keychain, see ``SyncSecret``), so it may be stored as a plain file
/// outside the vault (`Application Support/Note62/<vaultID>/sync/account.json`).
public struct SyncAccount: Codable, Equatable, Sendable {
    public var kind: SyncAdapterKind
    public var isEnabled: Bool
    /// The vault folder on the WebDAV server.
    public var webDAVURL: String
    public var s3Endpoint: String
    public var s3Region: String
    public var s3Bucket: String
    /// The vault folder inside the bucket.
    public var s3Prefix: String
    /// `https://endpoint/bucket/key` (most servers) instead of `https://bucket.endpoint/key` (AWS).
    public var s3PathStyle: Bool
    /// Result of the last successful test of the connection; cleared when the connection changes.
    public var webDAVProfile: WebDAVServerProfile?
    public var s3Profile: S3ServerProfile?
    public var protection: SyncProtection?
    public var testedAt: Date?
    /// The names of the extra HTTP headers sent with every request (for a reverse proxy that checks its own header
    /// before it lets a request through). The values are secrets and live in the Keychain
    /// (``SyncCredentialStore/headerValues(for:)``), never here.
    public var customHeaderNames: [String]
    /// The data on the server are encrypted by this client (`docs/adr/0007-sifrovani-vaultu.md`). It says what the
    /// server holds, not a secret: the key lives in the Keychain (``KeychainVaultKeyStore``), never here. It is switched on
    /// when the server is set up (or joined) as an encrypted vault and never off for the same account: turning
    /// encryption off means setting the account up again.
    public var isEncrypted: Bool
    /// The recovery key of the encrypted vault was made but the user has not confirmed that they saved it (it is set
    /// before the vault is created or the key renewed, and cleared by the confirmation). While it is set, the key is
    /// renewed and shown again before the synchronization is turned on, so a key nobody saw never stays the only one.
    public var recoveryKeyPending: Bool
    /// The vault was connected from a server and its first download has not finished: the server is only read
    /// (``SyncService/isInitialDownloadPending``).
    public var initialDownloadPending = false

    public init(
        kind: SyncAdapterKind = .webDAV, isEnabled: Bool = false, webDAVURL: String = "", s3Endpoint: String = "",
        s3Region: String = "", s3Bucket: String = "", s3Prefix: String = "", s3PathStyle: Bool = true,
        customHeaderNames: [String] = [], isEncrypted: Bool = false,
        recoveryKeyPending: Bool = false
    ) {
        self.kind = kind
        self.isEnabled = isEnabled
        self.webDAVURL = webDAVURL
        self.s3Endpoint = s3Endpoint
        self.s3Region = s3Region
        self.s3Bucket = s3Bucket
        self.s3Prefix = s3Prefix
        self.s3PathStyle = s3PathStyle
        self.customHeaderNames = customHeaderNames
        self.isEncrypted = isEncrypted
        self.recoveryKeyPending = recoveryKeyPending
    }

    private enum CodingKeys: String, CodingKey {
        case kind, isEnabled, webDAVURL, s3Endpoint, s3Region, s3Bucket, s3Prefix, s3PathStyle
        case webDAVProfile, s3Profile, protection, testedAt, customHeaderNames, isEncrypted, recoveryKeyPending
        case initialDownloadPending
    }

    // An account saved before the headers or the encryption existed lacks those fields: none, not an unreadable file.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(SyncAdapterKind.self, forKey: .kind)
        isEnabled = try container.decode(Bool.self, forKey: .isEnabled)
        webDAVURL = try container.decode(String.self, forKey: .webDAVURL)
        s3Endpoint = try container.decode(String.self, forKey: .s3Endpoint)
        s3Region = try container.decode(String.self, forKey: .s3Region)
        s3Bucket = try container.decode(String.self, forKey: .s3Bucket)
        s3Prefix = try container.decode(String.self, forKey: .s3Prefix)
        s3PathStyle = try container.decode(Bool.self, forKey: .s3PathStyle)
        webDAVProfile = try container.decodeIfPresent(WebDAVServerProfile.self, forKey: .webDAVProfile)
        s3Profile = try container.decodeIfPresent(S3ServerProfile.self, forKey: .s3Profile)
        protection = try container.decodeIfPresent(SyncProtection.self, forKey: .protection)
        testedAt = try container.decodeIfPresent(Date.self, forKey: .testedAt)
        customHeaderNames = try container.decodeIfPresent([String].self, forKey: .customHeaderNames) ?? []
        isEncrypted = try container.decodeIfPresent(Bool.self, forKey: .isEncrypted) ?? false
        recoveryKeyPending = try container.decodeIfPresent(Bool.self, forKey: .recoveryKeyPending) ?? false
        initialDownloadPending = try container.decodeIfPresent(Bool.self, forKey: .initialDownloadPending) ?? false
    }

    /// True when the fields that decide where the files go are the same (the probe result is still valid).
    func sameConnection(as other: SyncAccount) -> Bool {
        kind == other.kind && webDAVURL == other.webDAVURL && s3Endpoint == other.s3Endpoint
            && s3Region == other.s3Region && s3Bucket == other.s3Bucket && s3Prefix == other.s3Prefix
            && s3PathStyle == other.s3PathStyle && customHeaderNames == other.customHeaderNames
    }

    /// What of an account takes part in ``sameIdentity(as:)``, and what does not and why. Every stored property of the
    /// account is in one of the two lists (a test keeps it so: a field added later must be placed in one of them).
    static let identityFields: Set<String> = [
        "kind", "isEnabled", "webDAVURL", "s3Endpoint", "s3Region", "s3Bucket", "s3Prefix", "s3PathStyle",
        "customHeaderNames", "isEncrypted",
    ]
    static let nonIdentityFields: [String: String] = [
        "webDAVProfile": "the result of the probe, measured again by itself (reprobe) without a change of the place",
        "s3Profile": "the result of the probe, as above",
        "protection": "the result of the probe, as above",
        "testedAt": "the time of the probe",
        "recoveryKeyPending": "a decision about a key, not a part of the connection",
        "initialDownloadPending": "how far the first download is, not a part of the connection",
    ]

    /// Everything that decides where the files go, as whom and in which mode is the same: the connection, the switch of
    /// the synchronization and the encryption. The values of the credentials and of the extra headers are not in the
    /// account (they live in the Keychain), see ``AccountSnapshot``.
    func sameIdentity(as other: SyncAccount) -> Bool {
        sameConnection(as: other) && isEnabled == other.isEnabled && isEncrypted == other.isEncrypted
    }

    /// Where the files go, as one text: the folder URL (WebDAV) or the endpoint, bucket and prefix (S3). Two accounts
    /// with the same address are the same place.
    public var address: String {
        switch kind {
        case .webDAV: webDAVURL.trimmingCharacters(in: .whitespacesAndNewlines)
        case .s3:
            [s3Endpoint, s3Bucket, s3Prefix].map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "|")
        }
    }

    /// The server of the account (host and port), `nil` for an address that is not valid. Credentials and extra headers
    /// of this account are sent only to the same server.
    var hostKey: String? {
        switch kind {
        case .webDAV: webDAVBaseURL.flatMap(Self.hostKey)
        case .s3: Self.httpURL(s3Endpoint).flatMap(Self.hostKey)
        }
    }

    private static func hostKey(_ url: URL) -> String? {
        guard let host = url.host?.lowercased(), let scheme = url.scheme?.lowercased() else { return nil }
        // The scheme is part of it: what was meant for https must not go over http.
        return "\(scheme)://\(host):\(url.port ?? (scheme == "https" ? 443 : 80))"
    }

    /// Whether the two accounts are, or contain one another, the same place: the same folder, or one inside the other
    /// (the same bucket with a prefix inside the other prefix). A conversion never goes there: a place inside the old one
    /// would show up in the old one's listing, and an old one inside the new would not be empty.
    func sharesPlace(with other: SyncAccount) -> Bool {
        guard kind == other.kind else { return false }
        switch kind {
        case .webDAV:
            guard let a = webDAVBaseURL, let b = other.webDAVBaseURL else { return address == other.address }
            return Self.sameHost(a, b) && Self.nested(Self.webDAVFolders(of: a), Self.webDAVFolders(of: b))
        case .s3:
            guard let a = httpHost(s3Endpoint), let b = httpHost(other.s3Endpoint) else {
                return address == other.address
            }
            return a == b
                && s3Bucket.trimmingCharacters(in: .whitespaces).lowercased()
                    == other.s3Bucket.trimmingCharacters(in: .whitespaces).lowercased()
                && Self.nested(Self.s3Folders(s3Prefix), Self.s3Folders(other.s3Prefix))
        }
    }

    private func httpHost(_ text: String) -> String? {
        guard let url = Self.httpURL(text), let host = url.host?.lowercased() else { return nil }
        return "\(host):\(url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80))"
    }

    private static func sameHost(_ a: URL, _ b: URL) -> Bool {
        func key(_ url: URL) -> String {
            "\(url.host?.lowercased() ?? ""):\(url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80))"
        }
        return key(a) == key(b)
    }

    /// The folders of a WebDAV place, the one way to read them for every comparison: they are taken from the path as it is
    /// written in the URL (percent-encoded), split at its slashes, and each folder is decoded exactly once (so `%2F`
    /// stays a part of one name, and `%2520` is the name `%20`, not a space), then put in the same Unicode form. They are
    /// compared with their case: `Notes` and `notes` are two places on the WebDAV servers that matter (a Linux file
    /// system, `note62d`); a server that does not tell them apart (macOS, Windows) is caught by the marker the conversion
    /// writes to the new place. The trailing slash, the host, the port and the scheme are not part of it.
    static func webDAVFolders(of url: URL) -> [String] {
        let encoded = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? url.path
        return encoded.split(separator: "/").map { folder in
            (folder.removingPercentEncoding ?? String(folder)).precomposedStringWithCanonicalMapping
        }
    }

    /// The folders of an S3 key prefix: the keys are bytes and the prefix is not percent-encoded, so it is compared as it
    /// is written, with its case.
    private static func s3Folders(_ prefix: String) -> [String] {
        prefix.split(separator: "/").map(String.init)
    }

    /// One is the beginning of the other (also when they are equal; an empty path is the beginning of every path).
    private static func nested(_ a: [String], _ b: [String]) -> Bool {
        let count = min(a.count, b.count)
        return Array(a.prefix(count)) == Array(b.prefix(count))
    }

    /// Drops the probe result.
    mutating func forgetProbe() {
        webDAVProfile = nil
        s3Profile = nil
        protection = nil
        testedAt = nil
    }

    /// Whether the capability probe has run for the current connection.
    public var isTested: Bool {
        switch kind {
        case .webDAV: webDAVProfile != nil
        case .s3: s3Profile != nil
        }
    }

    /// The remote folder as URL (WebDAV), `nil` for a text that is not an http(s) URL.
    var webDAVBaseURL: URL? {
        Self.httpURL(webDAVURL)
    }

    var s3Configuration: S3Configuration? {
        let region = s3Region.trimmingCharacters(in: .whitespaces)
        let bucket = s3Bucket.trimmingCharacters(in: .whitespaces)
        guard let endpoint = Self.httpURL(s3Endpoint), !bucket.isEmpty, !region.isEmpty else { return nil }
        return S3Configuration(
            endpoint: endpoint, region: region, bucket: bucket, prefix: s3Prefix,
            addressing: s3PathStyle ? .pathStyle : .virtualHost)
    }

    private static func httpURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https", url.host?.isEmpty == false,
            // `https://user:password@host/` would put the password into account.json and into the requests.
            url.user == nil, url.password == nil
        else { return nil }
        return url
    }
}

/// The secrets of an account. They live only in the Keychain and in memory: never in a file, a log or an error
/// message (the description is redacted).
public enum SyncSecret: Codable, Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    case webDAV(user: String, password: String)
    case s3(accessKeyID: String, secretAccessKey: String)

    public var description: String {
        switch self {
        case .webDAV: "SyncSecret.webDAV(<redacted>)"
        case .s3: "SyncSecret.s3(<redacted>)"
        }
    }

    public var debugDescription: String { description }

    /// The kind of account the secret belongs to.
    public var kind: SyncAdapterKind {
        switch self {
        case .webDAV: .webDAV
        case .s3: .s3
        }
    }

    /// The user name or the access key ID, which the settings show again (the secret part is never shown).
    public var identity: String {
        switch self {
        case .webDAV(let user, _): user
        case .s3(let accessKeyID, _): accessKeyID
        }
    }
}

/// Where the secrets live (the Keychain in the app, a dictionary in tests).
public protocol SyncCredentialStore: Sendable {
    func secret(for vault: UUID) async throws -> SyncSecret?
    func setSecret(_ secret: SyncSecret, for vault: UUID) async throws
    func removeSecret(for vault: UUID) async throws
    /// The values of the extra HTTP headers of the account by name (``SyncAccount/customHeaderNames``). Secrets as
    /// well: they are kept and handled like the password.
    func headerValues(for vault: UUID) async throws -> [String: String]
    /// Replaces all values (an empty dictionary removes them).
    func setHeaderValues(_ values: [String: String], for vault: UUID) async throws
}

extension SyncCredentialStore {
    /// A store that knows no header values (a test double): there are none, and none can be stored.
    public func headerValues(for vault: UUID) async throws -> [String: String] { [:] }

    public func setHeaderValues(_ values: [String: String], for vault: UUID) async throws {
        guard values.isEmpty else { throw SyncSetupError.keychain("headers are not supported by this store") }
    }
}

/// Where the accounts (without secrets) live.
public protocol SyncAccountStore: Sendable {
    func load(vault: UUID) -> SyncAccount?
    func save(_ account: SyncAccount, vault: UUID) throws
}

/// The account in `Application Support/Note62/<vaultID>/sync/account.json`, next to the sync state.
public struct FileSyncAccountStore: SyncAccountStore {
    private let applicationSupport: URL

    public init(applicationSupport: URL) {
        self.applicationSupport = applicationSupport
    }

    private func url(_ vault: UUID) -> URL {
        VaultSupportFolders.sync(applicationSupport: applicationSupport, vaultID: vault)
            .appendingPathComponent("account.json")
    }

    public func load(vault: UUID) -> SyncAccount? {
        guard let data = try? Data(contentsOf: url(vault)) else { return nil }
        return try? JSONDecoder().decode(SyncAccount.self, from: data)
    }

    public func save(_ account: SyncAccount, vault: UUID) throws {
        let file = url(vault)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(account).write(to: file, options: .atomic)
    }
}

/// Accounts and secrets in memory, for tests and the debug runs of the app (nothing is stored on disk).
public final class InMemorySyncStores: SyncAccountStore, SyncCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var accounts: [UUID: SyncAccount] = [:]
    private var secrets: [UUID: SyncSecret] = [:]
    private var headers: [UUID: [String: String]] = [:]

    public init() {}

    public func load(vault: UUID) -> SyncAccount? {
        lock.withLock { accounts[vault] }
    }

    public func save(_ account: SyncAccount, vault: UUID) throws {
        lock.withLock { accounts[vault] = account }
    }

    public func secret(for vault: UUID) async throws -> SyncSecret? {
        lock.withLock { secrets[vault] }
    }

    public func setSecret(_ secret: SyncSecret, for vault: UUID) async throws {
        lock.withLock { secrets[vault] = secret }
    }

    public func removeSecret(for vault: UUID) async throws {
        lock.withLock { secrets[vault] = nil }
    }

    public func headerValues(for vault: UUID) async throws -> [String: String] {
        lock.withLock { headers[vault] ?? [:] }
    }

    public func setHeaderValues(_ values: [String: String], for vault: UUID) async throws {
        lock.withLock { headers[vault] = values.isEmpty ? nil : values }
    }
}
