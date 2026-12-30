import Foundation
import LockKit
import SyncKit
import VaultKit

/// What can be wrong with the set-up of the synchronization (as opposed to a failure of a run).
public enum SyncSetupError: Error, Equatable, Sendable {
    /// The address or the bucket is missing or not valid.
    case notConfigured
    case missingCredentials
    /// The connection was not tested yet, so the capabilities of the server are not known.
    case notTested
    /// The Keychain refused (an unsigned build, a locked keychain); the text is the system one.
    case keychain(String)
    /// An extra HTTP header the account may not have (a forbidden or invalid name, a missing value). Names only,
    /// never a value.
    case header(CustomHeaders.Problem)
    /// The encryption of the account cannot be set up, opened or changed (a password, a key, a server that is not
    /// empty); see ``SyncEncryptionProblem``.
    case encryption(SyncEncryptionProblem)
}

/// Why a run did not finish, in terms the settings and the popover can explain.
public struct SyncFailure: Equatable, Sendable {
    public enum Kind: Sendable, Equatable {
        case notConfigured
        /// The server refused the credentials. Retrying does not help until the user fixes them.
        case unauthorized
        case network
        case server
        /// The vault or the server lost so many files that it looks like a failure, not a deletion; the user has to
        /// confirm before anything is deleted.
        case suspiciousDeletion
        /// The first run found notes on this device and on the server: the user chooses how to join them
        /// (``SyncService/firstSyncQuestion``, ``SyncService/decideFirstSync(_:)``). Nothing was transferred.
        case firstSyncDecision
        /// The server holds an encrypted vault and this device has no (valid) key: only the password helps.
        case passwordRequired
        /// The account is encrypted, but the server no longer presents an encrypted vault (its owner turned the
        /// encryption off or the server was replaced). Nothing is uploaded: only the user decides how to go on.
        case serverNotEncrypted
        /// The encryption layer refused what the server holds (a missing or foreign header, a damaged file).
        case encryption
        case other
    }

    public var kind: Kind
    /// A short technical description (a status code, a path), never a secret or a response body.
    public var detail: String

    public init(kind: Kind, detail: String = "") {
        self.kind = kind
        self.detail = detail
    }

    public init(_ error: any Error) {
        switch error {
        case let error as SyncSetupError:
            switch error {
            case .notConfigured, .notTested, .header: self.init(kind: .notConfigured)
            case .missingCredentials: self.init(kind: .unauthorized)
            case .keychain(let message): self.init(kind: .other, detail: message)
            case .encryption(let problem): self.init(problem)
            }
        case let error as VaultEncryptionError:
            self.init(error)
        case let error as SyncAdapterError:
            switch error {
            case .unauthorized: self.init(kind: .unauthorized)
            case .network(let message): self.init(kind: .network, detail: message)
            case .server(let message), .notFound(let message), .tooLarge(let message), .rejected(let message),
                .preconditionFailed(let message), .alreadyExists(let message):
                self.init(kind: .server, detail: message)
            }
        case let error as SyncError:
            switch error {
            case .suspiciousRemoteDeletion(let missing, let known), .suspiciousLocalDeletion(let missing, let known):
                self.init(kind: .suspiciousDeletion, detail: "\(missing)/\(known)")
            case .firstSyncNeedsDecision(let localFiles, let remoteFiles):
                self.init(kind: .firstSyncDecision, detail: "\(localFiles)/\(remoteFiles)")
            case .unsupportedStateVersion, .alreadyRunning, .cannotReplaceRemoteName:
                self.init(kind: .other, detail: String(describing: error))
            }
        default:
            self.init(kind: .other, detail: (error as NSError).localizedDescription)
        }
    }

    private init(_ problem: SyncEncryptionProblem) {
        switch problem {
        case .passwordRequired, .wrongPassword: self.init(kind: .passwordRequired)
        case .serverNotEncrypted: self.init(kind: .serverNotEncrypted)
        case .unreachable(let detail): self.init(kind: .network, detail: detail)
        case .other(let detail): self.init(kind: .encryption, detail: detail)
        default: self.init(kind: .encryption)
        }
    }

    private init(_ error: VaultEncryptionError) {
        switch SyncEncryptionProblem(error) {
        case .other(let detail): self.init(kind: .encryption, detail: detail)
        case let problem: self.init(problem)
        }
    }

    /// Whether the service tries again by itself (with a growing pause). It does not when only the user can help.
    public var retriesAutomatically: Bool {
        switch kind {
        case .network, .server, .encryption, .serverNotEncrypted, .other: true
        case .notConfigured, .unauthorized, .suspiciousDeletion, .firstSyncDecision, .passwordRequired: false
        }
    }
}

/// What turns an account into a running engine, and a set-up into a tested account. The app uses
/// ``LiveSyncBackend`` (WebDAV and S3 over the network, the Keychain), tests and debug runs ``MemorySyncBackend``.
public protocol SyncBackend: Sendable {
    /// Tests the connection with the capability probe and returns the account with the measured profile.
    func probe(_ account: SyncAccount, secret: SyncSecret) async throws -> SyncAccount
    /// The same with the extra HTTP headers of the account (by name). A backend that does not use headers keeps the
    /// default, which ignores them.
    func probe(_ account: SyncAccount, secret: SyncSecret, headers: [String: String]) async throws -> SyncAccount
    /// The raw adapter of the account, without the encryption layer. Only for what works on the encryption header
    /// itself (``VaultEncryption``: looking at what the server holds, setting up, opening, the password); the engine
    /// never gets it (``makeEngine(account:vault:principal:allowMassDeletion:preparation:)``).
    func makeAdapter(account: SyncAccount, vault: Vault) async throws -> any SyncAdapter
    /// The engine of a vault. `allowMassDeletion` is the confirmation of a deletion that looked like a failure.
    /// `principal` is the user name or the access key ID the engine works as: the synchronization state belongs to
    /// the pair of the server and the principal (a server may show different files to different users), so
    /// another principal starts from an empty state while a rotated password keeps it. The adapter of the engine is
    /// what `preparation` makes of the raw one (the encryption layer, or the guard against an encrypted server):
    /// the backend has no way to hand the engine an adapter without it.
    func makeEngine(
        account: SyncAccount, vault: Vault, principal: String, allowMassDeletion: Bool,
        preparation: AdapterPreparation
    ) async throws -> SyncEngine
    /// The notifications of the server of the account (a `note62d` that says what it can do), or `nil` when it has
    /// none: the service then relies on its own schedule alone.
    func makeNotifier(account: SyncAccount, vault: Vault) async throws -> ChangeNotifier?
    /// The raw adapter of another place than the stored account (the new place of a conversion), with the secret and
    /// the header values it is to be used with: nothing is read from, or written to, the store of the account.
    func makeAdapter(account: SyncAccount, secret: SyncSecret, headers: [String: String]) async throws
        -> any SyncAdapter
    /// Uploads the vault to `destination`, the prepared adapter of the new place (the encryption layer, or the guard
    /// of a readable place), and verifies it (``VaultConversion``). The state the upload leaves is what the
    /// synchronization of `target` goes on with when the account is switched (``ConvertedVault/adopt()``).
    func convert(
        vault: Vault, to destination: any SyncAdapter, target: SyncAccount, principal: String,
        progress: (@Sendable (VaultConversion.Progress) -> Void)?
    ) async throws -> ConvertedVault
    /// Notes that a conversion is about to write to its new place, so that the next start can tell the user if the app
    /// ended meanwhile (no secret in it). The same backend removes it again (``clearConversionNotice(vault:)``).
    func saveConversionNotice(_ notice: InterruptedConversion, vault: UUID)
    /// The notice of a conversion that was interrupted, or `nil`. Also drops what such a conversion left of its state.
    func interruptedConversion(vault: UUID) -> InterruptedConversion?
    func clearConversionNotice(vault: UUID)
}

/// A vault that was uploaded to a new place and verified: what it did, and the state it left for the synchronization
/// of that place.
public struct ConvertedVault: Sendable {
    public let outcome: VaultConversion.Outcome
    private let adoptState: @Sendable () -> Void
    private let discardState: @Sendable () -> Void

    public init(
        outcome: VaultConversion.Outcome, adopt: @escaping @Sendable () -> Void,
        discard: @escaping @Sendable () -> Void
    ) {
        self.outcome = outcome
        adoptState = adopt
        discardState = discard
    }

    /// The account is switched: the state becomes the one of the synchronization of the new place. Best effort: when it
    /// fails, the first run compares the files by content instead.
    public func adopt() { adoptState() }

    /// The conversion was given up: the state is dropped.
    public func discard() { discardState() }
}

extension SyncBackend {
    /// A backend that cannot reach another place (a test double that wraps one): no conversion.
    public func makeAdapter(
        account: SyncAccount, secret: SyncSecret, headers: [String: String]
    ) async throws -> any SyncAdapter {
        throw SyncSetupError.notConfigured
    }

    public func convert(
        vault: Vault, to destination: any SyncAdapter, target: SyncAccount, principal: String,
        progress: (@Sendable (VaultConversion.Progress) -> Void)?
    ) async throws -> ConvertedVault {
        throw SyncSetupError.notConfigured
    }

    public func saveConversionNotice(_ notice: InterruptedConversion, vault: UUID) {}
    public func interruptedConversion(vault: UUID) -> InterruptedConversion? { nil }
    public func clearConversionNotice(vault: UUID) {}
}

extension SyncBackend {
    public func probe(
        _ account: SyncAccount, secret: SyncSecret, headers: [String: String]
    ) async throws -> SyncAccount {
        try await probe(account, secret: secret)
    }

    public func makeNotifier(account: SyncAccount, vault: Vault) async throws -> ChangeNotifier? { nil }
}

/// WebDAV and S3 over the network with the secrets from a ``SyncCredentialStore``, the state and the history of
/// the vault in `Application Support/Note62/<vaultID>/`.
public struct LiveSyncBackend: SyncBackend {
    private let credentials: any SyncCredentialStore
    private let applicationSupport: URL
    private let deviceName: String

    public init(credentials: any SyncCredentialStore, applicationSupport: URL, deviceName: String) {
        self.credentials = credentials
        self.applicationSupport = applicationSupport
        self.deviceName = deviceName
    }

    public func probe(_ account: SyncAccount, secret: SyncSecret) async throws -> SyncAccount {
        try await probe(account, secret: secret, headers: [:])
    }

    public func probe(
        _ account: SyncAccount, secret: SyncSecret, headers: [String: String]
    ) async throws -> SyncAccount {
        var result = account
        result.forgetProbe()
        switch (account.kind, secret) {
        case (.webDAV, .webDAV(let user, let password)):
            guard let url = account.webDAVBaseURL else { throw SyncSetupError.notConfigured }
            let profile = try await WebDAVAdapter.probe(
                baseURL: url, credentials: StaticCredentialProvider(.basic(user: user, password: password)),
                extraHeaders: headers)
            result.webDAVProfile = profile
            result.protection = SyncProtection(profile.protection)
        case (.s3, .s3(let key, let secretKey)):
            guard let configuration = account.s3Configuration else { throw SyncSetupError.notConfigured }
            let profile = try await S3Adapter.probe(
                configuration: configuration,
                credentials: StaticS3CredentialProvider(S3Credential(accessKeyID: key, secretAccessKey: secretKey)))
            result.s3Profile = profile
            result.protection = SyncProtection(profile.protection)
        default:
            throw SyncSetupError.missingCredentials
        }
        result.testedAt = Date()
        return result
    }

    /// The extra headers of the account with their values from the store: only the names the account lists.
    private func storedHeaders(of account: SyncAccount, vault: UUID) async throws -> [String: String] {
        guard !account.customHeaderNames.isEmpty else { return [:] }
        let values = try await credentials.headerValues(for: vault)
        return values.filter { account.customHeaderNames.contains($0.key) }
    }

    public func makeNotifier(account: SyncAccount, vault: Vault) async throws -> ChangeNotifier? {
        #if canImport(Darwin)
        guard account.kind == .webDAV, let url = account.webDAVBaseURL, let profile = account.webDAVProfile,
            profile.note62d?.supports("notify") == true
        else { return nil }
        // The credentials are read once, here, and kept: a notifier that read the store at every request could send
        // the credentials of a new account to the server of the old one while the account is being replaced.
        guard case .webDAV(let user, let password)? = try await credentials.secret(for: vault.id) else { return nil }
        let adapter = WebDAVAdapter(
            baseURL: url, credentials: StaticCredentialProvider(.basic(user: user, password: password)),
            profile: profile, extraHeaders: try await storedHeaders(of: account, vault: vault.id))
        return ChangeNotifier(
            endpoint: {
                guard let endpoint = try await adapter.notificationEndpoint() else {
                    throw SyncAdapterError.server("no notifications")
                }
                return endpoint
            },
            connector: URLSessionChangeSocketConnector(), poll: { try await adapter.currentCursor() })
        #else
        return nil
        #endif
    }

    /// The state of one principal (a hash, so that no user name is in a path) next to `account.json`.
    static func stateFolder(applicationSupport: URL, vault: UUID, kind: SyncAdapterKind, principal: String) -> URL {
        let key = ContentHash.sha256Hex(Data("\(kind.rawValue)\n\(principal)".utf8)).prefix(16)
        return VaultSupportFolders.sync(applicationSupport: applicationSupport, vaultID: vault)
            .appendingPathComponent(VaultSupportFolder.syncStatePrefix + key, isDirectory: true)
    }

    /// The state in ``stateFolder(applicationSupport:vault:kind:principal:)``, used only for the folder it describes.
    static func stateStorage(
        applicationSupport: URL, vault: Vault, kind: SyncAdapterKind, principal: String
    ) -> FileSyncStateStorage {
        FileSyncStateStorage(
            directory: stateFolder(
                applicationSupport: applicationSupport, vault: vault.id, kind: kind, principal: principal),
            vault: vault)
    }

    /// The lock journal of the vault: this device's id and the encryption for the locked notes (the public key
    /// only; nothing here needs the password).
    static func lockSupport(for vault: Vault) -> SyncLockSupport {
        let root = vault.rootURL
        return SyncLockSupport(
            deviceID: VaultSession.persistentLockDeviceID(),
            encrypt: { data in
                let storage = LockKeyStorage(vaultRoot: root)
                guard let index = try? storage.loadIndex(), let files = try? storage.loadKeyFiles(),
                    let primary = files.first(where: { $0.kid == index.primaryKid })
                else { return nil }
                return try? LockedFile.encrypt(data, to: primary.lockPublicKey)
            },
            hasKey: { kid in
                (try? LockKeyStorage(vaultRoot: root).loadKeyFiles())?.contains { $0.kid == kid } == true
            })
    }

    public func makeAdapter(account: SyncAccount, vault: Vault) async throws -> any SyncAdapter {
        let adapter: any SyncAdapter
        switch account.kind {
        case .webDAV:
            guard let url = account.webDAVBaseURL else { throw SyncSetupError.notConfigured }
            guard let profile = account.webDAVProfile else { throw SyncSetupError.notTested }
            adapter = WebDAVAdapter(
                baseURL: url, credentials: StoredWebDAVCredentials(store: credentials, vault: vault.id),
                profile: profile, extraHeaders: try await storedHeaders(of: account, vault: vault.id))
        case .s3:
            guard let configuration = account.s3Configuration else { throw SyncSetupError.notConfigured }
            guard let profile = account.s3Profile else { throw SyncSetupError.notTested }
            adapter = S3Adapter(
                configuration: configuration, credentials: StoredS3Credentials(store: credentials, vault: vault.id),
                profile: profile)
        }
        return adapter
    }

    public func makeAdapter(
        account: SyncAccount, secret: SyncSecret, headers: [String: String]
    ) async throws -> any SyncAdapter {
        switch (account.kind, secret) {
        case (.webDAV, .webDAV(let user, let password)):
            guard let url = account.webDAVBaseURL else { throw SyncSetupError.notConfigured }
            guard let profile = account.webDAVProfile else { throw SyncSetupError.notTested }
            return WebDAVAdapter(
                baseURL: url, credentials: StaticCredentialProvider(.basic(user: user, password: password)),
                profile: profile, extraHeaders: headers)
        case (.s3, .s3(let key, let secretKey)):
            guard let configuration = account.s3Configuration else { throw SyncSetupError.notConfigured }
            guard let profile = account.s3Profile else { throw SyncSetupError.notTested }
            return S3Adapter(
                configuration: configuration,
                credentials: StaticS3CredentialProvider(S3Credential(accessKeyID: key, secretAccessKey: secretKey)),
                profile: profile)
        default:
            throw SyncSetupError.missingCredentials
        }
    }

    public func convert(
        vault: Vault, to destination: any SyncAdapter, target: SyncAccount, principal: String,
        progress: (@Sendable (VaultConversion.Progress) -> Void)?
    ) async throws -> ConvertedVault {
        let real = Self.stateFolder(
            applicationSupport: applicationSupport, vault: vault.id, kind: target.kind, principal: principal)
        // Beside the state of the synchronization of the old place, which stays as it is until the account is switched.
        let staging = real.deletingLastPathComponent().appendingPathComponent(
            "conversion-\(UUID().uuidString.lowercased())", isDirectory: true)
        let discard: @Sendable () -> Void = { try? FileManager.default.removeItem(at: staging) }
        do {
            let outcome = try await VaultConversion.transfer(
                local: VaultLocalStore(vault: vault, syncsLockJournal: true), destination: destination,
                options: SyncOptions(deviceName: deviceName), lock: Self.lockSupport(for: vault),
                storage: FileSyncStateStorage(directory: staging, vault: vault), progress: progress)
            return ConvertedVault(
                outcome: outcome,
                adopt: {
                    try? FileManager.default.removeItem(at: real)
                    try? FileManager.default.moveItem(at: staging, to: real)
                },
                discard: discard)
        } catch {
            discard()
            throw error
        }
    }

    private func noticeURL(_ vault: UUID) -> URL {
        VaultSupportFolders.sync(applicationSupport: applicationSupport, vaultID: vault)
            .appendingPathComponent("conversion-interrupted.json")
    }

    public func saveConversionNotice(_ notice: InterruptedConversion, vault: UUID) {
        let url = noticeURL(vault)
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(notice) { try? data.write(to: url, options: .atomic) }
    }

    public func interruptedConversion(vault: UUID) -> InterruptedConversion? {
        // The state a conversion staged beside the real one is useless after the app ended in the middle of it.
        let folder = VaultSupportFolders.sync(applicationSupport: applicationSupport, vaultID: vault)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix("conversion-") && name != "conversion-interrupted.json" {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        guard let data = try? Data(contentsOf: noticeURL(vault)) else { return nil }
        return try? JSONDecoder().decode(InterruptedConversion.self, from: data)
    }

    public func clearConversionNotice(vault: UUID) {
        try? FileManager.default.removeItem(at: noticeURL(vault))
    }

    public func makeEngine(
        account: SyncAccount, vault: Vault, principal: String, allowMassDeletion: Bool,
        preparation: AdapterPreparation
    ) async throws -> SyncEngine {
        let adapter = try await preparation.prepare(try await makeAdapter(account: account, vault: vault))
        var options = SyncOptions(deviceName: deviceName)
        options.allowMassRemoteDeletion = allowMassDeletion
        options.allowMassLocalDeletion = allowMassDeletion
        // The shared ID of the vault (#1008): written to a server that has none; another ID on the server is
        // reported (`SyncEngine.sharedVaultID`, `SyncService.watchServerVaultID`) and the app adopts it.
        options.vaultID = vault.id
        // The same instance as the write tools of the MCP server use (`SharedVersionHistories`).
        let history = SharedVersionHistories.history(
            directory: VaultSupportFolders.history(applicationSupport: applicationSupport, vaultID: vault.id),
            deviceName: deviceName)
        return SyncEngine(
            local: VaultLocalStore(vault: vault, syncsLockJournal: true),
            adapter: adapter,
            storage: Self.stateStorage(
                applicationSupport: applicationSupport, vault: vault, kind: account.kind, principal: principal),
            history: history, options: options, lock: Self.lockSupport(for: vault),
            newNotes: VaultNewNoteRules.make(vault))
    }
}

/// The credential of a WebDAV account, read from the store before every request (a changed password is picked up
/// without rebuilding the adapter).
struct StoredWebDAVCredentials: WebDAVCredentialProvider {
    let store: any SyncCredentialStore
    let vault: UUID

    func credential() async throws -> WebDAVCredential? {
        guard case .webDAV(let user, let password)? = try await store.secret(for: vault) else {
            throw SyncAdapterError.unauthorized
        }
        return .basic(user: user, password: password)
    }
}

struct StoredS3Credentials: S3CredentialProvider {
    let store: any SyncCredentialStore
    let vault: UUID

    func credential() async throws -> S3Credential? {
        guard case .s3(let key, let secret)? = try await store.secret(for: vault) else {
            throw SyncAdapterError.unauthorized
        }
        return S3Credential(accessKeyID: key, secretAccessKey: secret)
    }
}

extension SyncProtection {
    init(_ protection: WebDAVServerProfile.Protection) {
        switch protection {
        case .yes: self = .full
        case .partial: self = .partial
        case .no: self = .none
        }
    }

    init(_ protection: S3ServerProfile.Protection) {
        switch protection {
        case .yes: self = .full
        case .partial: self = .partial
        case .no: self = .none
        }
    }
}

/// A server in memory (``InMemoryRemoteServer``) behind the engine, the state and the history in memory: for tests
/// and for the debug runs of the app that must not touch a network or the Keychain.
public struct MemorySyncBackend: SyncBackend {
    /// The server of every address that has no server of its own (``place(_:at:)``).
    public let server: InMemoryRemoteServer
    private let places = MemoryPlaces()
    public let adapterHooks: AdapterHooks
    private let deviceName: String
    private let states = StatesByPrincipal()
    private let history = InMemorySyncHistory()
    /// What the probe returns; the default is a server that protects concurrent writes.
    public var protection: SyncProtection
    /// What the adapter of the engine can do (a test adds the change token to get a cursor).
    public var capabilities: SyncCapabilities = .full
    /// The notifications of this "server" (a test brings its own socket); `nil` for a server without them.
    public var notifier: ChangeNotifier?
    /// What the adapter says its listings left out (a test of what the popover shows).
    public var listingIssues: [ListingIssue] = []
    /// The size limit of the files of the engine (a test makes it small).
    public var maximumFileSize: Int64 = SyncOptions(deviceName: "").maximumFileSize
    /// Whether the engine shares the ID of the vault through the server (#1008), as the live backend does; off by
    /// default, so that the listings of the other tests hold only their notes.
    public var sharesVaultID = false
    /// Lock support of the engine, as the live backend has it; off by default.
    public var lockSupport: (@Sendable (Vault) -> SyncLockSupport)?
    /// What the probe was given as headers, the last time (a test looks at it).
    let probedHeaders = RecordedHeaders()

    public init(
        server: InMemoryRemoteServer = InMemoryRemoteServer(), hooks: AdapterHooks = AdapterHooks(),
        deviceName: String = "Test Mac", protection: SyncProtection = .full
    ) {
        self.server = server
        self.adapterHooks = hooks
        self.deviceName = deviceName
        self.protection = protection
    }

    public func probe(
        _ account: SyncAccount, secret: SyncSecret, headers: [String: String]
    ) async throws -> SyncAccount {
        probedHeaders.set(headers)
        return try await probe(account, secret: secret)
    }

    public func makeNotifier(account: SyncAccount, vault: Vault) async throws -> ChangeNotifier? { notifier }

    public func probe(_ account: SyncAccount, secret: SyncSecret) async throws -> SyncAccount {
        var result = account
        result.forgetProbe()
        switch account.kind {
        case .webDAV:
            guard account.webDAVBaseURL != nil else { throw SyncSetupError.notConfigured }
            result.webDAVProfile = WebDAVServerProfile()
        case .s3:
            guard account.s3Configuration != nil else { throw SyncSetupError.notConfigured }
            result.s3Profile = S3ServerProfile()
        }
        result.protection = protection
        result.testedAt = Date()
        return result
    }

    public func makeAdapter(account: SyncAccount, vault: Vault) async throws -> any SyncAdapter {
        guard account.isTested else { throw SyncSetupError.notTested }
        return InMemorySyncAdapter(
            server: places.server(at: account.address) ?? server, capabilities: capabilities, hooks: adapterHooks,
            issues: listingIssues)
    }

    public func saveConversionNotice(_ notice: InterruptedConversion, vault: UUID) { places.setNotice(notice, vault) }
    public func interruptedConversion(vault: UUID) -> InterruptedConversion? { places.notice(vault) }
    public func clearConversionNotice(vault: UUID) { places.setNotice(nil, vault) }

    /// Makes `place` the server of the accounts with this address (see ``SyncAccount/address``); the others keep
    /// ``server``.
    public func place(_ place: InMemoryRemoteServer, at address: String) { places.set(place, at: address) }

    public func makeAdapter(
        account: SyncAccount, secret: SyncSecret, headers: [String: String]
    ) async throws -> any SyncAdapter {
        guard account.isTested else { throw SyncSetupError.notTested }
        guard secret.kind == account.kind else { throw SyncSetupError.missingCredentials }
        return InMemorySyncAdapter(
            server: places.server(at: account.address) ?? server, capabilities: capabilities, hooks: adapterHooks,
            issues: listingIssues)
    }

    public func convert(
        vault: Vault, to destination: any SyncAdapter, target: SyncAccount, principal: String,
        progress: (@Sendable (VaultConversion.Progress) -> Void)?
    ) async throws -> ConvertedVault {
        let staging = InMemoryStateStorage()
        let key = "\(target.kind.rawValue)\n\(principal)"
        let outcome = try await VaultConversion.transfer(
            local: VaultLocalStore(vault: vault), destination: destination,
            options: SyncOptions(deviceName: deviceName, maximumFileSize: maximumFileSize), storage: staging,
            progress: progress)
        return ConvertedVault(outcome: outcome, adopt: { [states] in states.set(staging, for: key) }, discard: {})
    }

    public func makeEngine(
        account: SyncAccount, vault: Vault, principal: String, allowMassDeletion: Bool,
        preparation: AdapterPreparation
    ) async throws -> SyncEngine {
        let adapter = try await preparation.prepare(try await makeAdapter(account: account, vault: vault))
        var options = SyncOptions(deviceName: deviceName, maximumFileSize: maximumFileSize)
        options.allowMassRemoteDeletion = allowMassDeletion
        options.allowMassLocalDeletion = allowMassDeletion
        if sharesVaultID { options.vaultID = vault.id }
        return SyncEngine(
            local: VaultLocalStore(vault: vault, syncsLockJournal: lockSupport != nil),
            adapter: adapter,
            storage: states.storage(for: "\(account.kind.rawValue)\n\(principal)"), history: history, options: options,
            lock: lockSupport?(vault), newNotes: VaultNewNoteRules.make(vault))
    }
}
