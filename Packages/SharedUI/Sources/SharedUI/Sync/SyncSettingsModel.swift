import Foundation
import Observation
import SyncKit

/// The form of Settings › Synchronization (docs/09): the adapter, the address, the credentials, the test of the
/// connection and the switch for the vault. The secret part of the credentials is only in the fields while the
/// user types it; after saving it is in the Keychain and the field is empty.
@MainActor
@Observable
public final class SyncSettingsModel {
    public enum TestState: Equatable {
        case idle
        case testing
        /// The connection works; the protection against concurrent writes is what the probe measured.
        case passed(SyncProtection)
        case failed(SyncFailure)
    }

    /// One extra HTTP header of the form. The value is only what was typed: a header that is already stored keeps its
    /// value (the Keychain's) while ``value`` stays empty.
    public struct HeaderRow: Identifiable, Equatable, Sendable {
        public let id: UUID
        public var name: String
        public var value: String

        public init(id: UUID = UUID(), name: String = "", value: String = "") {
            self.id = id
            self.name = name
            self.value = value
        }
    }

    public let service: SyncService
    public var kind: SyncAdapterKind = .webDAV { didSet { if kind != oldValue { draftChanged() } } }
    public var webDAVURL = "" { didSet { if webDAVURL != oldValue { draftChanged() } } }
    public var user = "" { didSet { if user != oldValue { draftChanged() } } }
    public var password = "" { didSet { if password != oldValue { draftChanged() } } }
    public var s3Endpoint = "" { didSet { if s3Endpoint != oldValue { draftChanged() } } }
    public var s3Region = "" { didSet { if s3Region != oldValue { draftChanged() } } }
    public var s3Bucket = "" { didSet { if s3Bucket != oldValue { draftChanged() } } }
    public var s3Prefix = "" { didSet { if s3Prefix != oldValue { draftChanged() } } }
    public var s3PathStyle = true { didSet { if s3PathStyle != oldValue { draftChanged() } } }
    public var accessKeyID = "" { didSet { if accessKeyID != oldValue { draftChanged() } } }
    public var secretKey = "" { didSet { if secretKey != oldValue { draftChanged() } } }

    /// The extra headers (for a reverse proxy that wants its own header, `docs/06-sync.md`).
    public var headers: [HeaderRow] = [] { didSet { if headers != oldValue { draftChanged() } } }

    public private(set) var testState: TestState = .idle
    /// Why the last save or switch failed (the Keychain refused, the connection was never tested).
    public internal(set) var setupError: SyncSetupError?
    /// The Keychain holds a secret for this vault (so the password field may stay empty).
    public private(set) var hasStoredSecret = false

    // MARK: Encryption (SyncSettingsModel+Encryption.swift)

    /// The user wants the data on the server encrypted (only for a server that is empty or already encrypted).
    public var encryptServer = false
    /// The password being typed: to set one up, or to open an encrypted server. Never stored, emptied after use.
    public var encryptionPassword = ""
    public var encryptionPasswordRepeat = ""
    /// The user confirmed that a lost password cannot be recovered without the recovery key.
    public var understandsPasswordLoss = false
    public internal(set) var encryptionStep: EncryptionStep = .idle
    /// Whether the vault on the server has a recovery key; `nil` while that is not known (SyncSettingsModel+RecoveryKey.swift).
    public internal(set) var hasRecoveryKey: Bool?
    /// Whether the vault key is shared through iCloud Keychain (SyncSettingsModel+KeySharing.swift).
    public internal(set) var keySharing: KeySharingState = .unavailable
    /// Whether the confirmation of the recovery key turns the synchronization on (it was set up just now).
    @ObservationIgnored var enablesAfterRecoveryKey = false
    @ObservationIgnored private var storedKind: SyncAdapterKind?
    @ObservationIgnored private var storedIdentity = ""
    /// The probe result for exactly the connection that is in the form now.
    @ObservationIgnored private var tested: SyncAccount?
    @ObservationIgnored private var loading = false
    /// Grows with every edit of the form and with every load: a result of an operation that started under an
    /// older revision (a test) belongs to a form that is gone.
    @ObservationIgnored private var revision = 0

    public init(service: SyncService) {
        self.service = service
    }

    /// Fills the form from the stored account and the Keychain.
    public func load() async {
        let account = service.account
        let stored = await service.storedCredentials()
        revision += 1
        loading = true
        kind = account.kind
        webDAVURL = account.webDAVURL
        s3Endpoint = account.s3Endpoint
        s3Region = account.s3Region
        s3Bucket = account.s3Bucket
        s3Prefix = account.s3Prefix
        s3PathStyle = account.s3PathStyle
        password = ""
        secretKey = ""
        encryptServer = account.isEncrypted
        // What was typed for a set-up that did not end (also after the credentials were removed) is not kept.
        encryptionPassword = ""
        encryptionPasswordRepeat = ""
        understandsPasswordLoss = false
        if encryptionStep == .needsPassword || encryptionStep == .needsNewVault { encryptionStep = .idle }
        headers = account.customHeaderNames.map { HeaderRow(name: $0) }
        storedKind = stored?.kind
        storedIdentity = stored?.identity ?? ""
        hasStoredSecret = stored != nil
        switch stored?.kind {
        case .webDAV?: user = stored?.identity ?? ""
        case .s3?: accessKeyID = stored?.identity ?? ""
        case nil: break
        }
        loading = false
        tested = account.isTested ? account : nil
        testState = account.protection.map { .passed($0) } ?? .idle
    }

    /// Forgets the error of the last action (a dialog that opens or closes starts clean).
    public func dismissSetupError() {
        setupError = nil
    }

    /// Whether the Keychain already holds a value for a header of this name (the form never shows it).
    public func hasStoredHeaderValue(_ name: String) -> Bool {
        service.account.customHeaderNames.contains(name.trimmingCharacters(in: .whitespaces))
    }

    /// Adds an empty row for a header.
    public func addHeader() {
        headers.append(HeaderRow())
    }

    public func removeHeader(_ id: UUID) {
        headers.removeAll { $0.id == id }
    }

    /// Why the headers of the form cannot be used (a forbidden or invalid name, a header without a value), or `nil`.
    public var headerProblem: CustomHeaders.Problem? {
        guard kind == .webDAV else { return nil }  // the headers belong to a WebDAV account
        let names = headers.map { $0.name.trimmingCharacters(in: .whitespaces) }
        let stored = Set(service.account.customHeaderNames)
        do {
            try CustomHeaders.validate(names: names)
            for (row, name) in zip(headers, names) {
                // A value is needed for a header that is new (or renamed); an old one keeps what the Keychain has.
                if row.value.isEmpty, !stored.contains(name) { throw CustomHeaders.Problem.invalidValue(name) }
                if !row.value.isEmpty { try CustomHeaders.validate(name: name, value: row.value) }
            }
        } catch let problem as CustomHeaders.Problem {
            return problem
        } catch {
            return nil
        }
        return nil
    }

    /// The values that were typed, by header name.
    private var typedHeaderValues: [String: String] {
        var result: [String: String] = [:]
        guard kind == .webDAV else { return result }
        for row in headers where !row.value.isEmpty {
            result[row.name.trimmingCharacters(in: .whitespaces)] = row.value
        }
        return result
    }

    private func draftChanged() {
        guard !loading else { return }
        revision += 1
        tested = nil
        testState = .idle
        setupError = nil
    }

    // MARK: Draft

    /// The connection of the form as an account (the switch and the probe result are not part of it).
    var draft: SyncAccount {
        var account = SyncAccount(
            kind: kind, isEnabled: service.account.isEnabled, webDAVURL: webDAVURL, s3Endpoint: s3Endpoint,
            s3Region: s3Region, s3Bucket: s3Bucket, s3Prefix: s3Prefix, s3PathStyle: s3PathStyle,
            customHeaderNames: kind == .webDAV ? headers.map { $0.name.trimmingCharacters(in: .whitespaces) } : [],
            isEncrypted: service.account.isEncrypted)
        if let tested { account.webDAVProfile = tested.webDAVProfile }
        if let tested { account.s3Profile = tested.s3Profile }
        return account
    }

    private var identity: String { kind == .webDAV ? user : accessKeyID }
    private var typedSecret: String { kind == .webDAV ? password : secretKey }

    /// The secret to test and store: what was typed, or `nil` for the one in the Keychain, which only counts when
    /// the user name is still the stored one.
    private func secretToUse() throws -> SyncSecret? {
        if !typedSecret.isEmpty && !identity.isEmpty {
            return kind == .webDAV
                ? .webDAV(user: user, password: password) : .s3(accessKeyID: accessKeyID, secretAccessKey: secretKey)
        }
        if typedSecret.isEmpty, hasStoredSecret, storedKind == kind, storedIdentity == identity { return nil }
        throw SyncSetupError.missingCredentials
    }

    /// Whether the form has what the test needs.
    public var canTest: Bool {
        guard headerProblem == nil else { return false }
        guard (try? secretToUse()) != nil || (typedSecret.isEmpty && hasStoredSecret && storedKind == kind) else {
            return false
        }
        switch kind {
        case .webDAV: return draft.webDAVBaseURL != nil
        case .s3: return draft.s3Configuration != nil
        }
    }

    /// The form differs from what is stored (a new address, a new password), so it has to be applied.
    public var hasChanges: Bool {
        let stored = service.account
        return !draft.sameConnection(as: stored) || !typedSecret.isEmpty || !typedHeaderValues.isEmpty
            || (identity != storedIdentity && !identity.isEmpty)
    }

    // MARK: Actions

    /// Tests the connection with the capability probe.
    public func test() async {
        setupError = nil
        testState = .testing
        let snapshot = draft
        let started = revision
        do {
            let secret = try secretToUse()
            let result = try await service.testConnection(snapshot, secret: secret, headerValues: typedHeaderValues)
            // The form changed while the probe ran: its result belongs to another connection.
            guard started == revision, !loading else { return }
            tested = result
            testState = .passed(result.protection ?? .none)
        } catch {
            guard started == revision, !loading else { return }
            tested = nil
            testState = .failed(SyncFailure(error))
        }
    }

    /// Turns the synchronization of this vault on (testing and storing the form first when needed) or off.
    public func setEnabled(_ on: Bool) async {
        setupError = nil
        if !on {
            await perform { try await self.service.setEnabled(false) }
            return
        }
        if service.isEnabled && !hasChanges { return }
        await enableSynchronization()
    }

    /// Stores the form (after a test of the connection) and keeps the switch as it is.
    public func apply(enable: Bool? = nil) async {
        setupError = nil
        // Encryption is set up only on a server the synchronization has not touched yet: a running plain one would
        // upload the vault readable to the new server before anything could be encrypted.
        if encryptServer, !service.account.isEncrypted, enable ?? service.isEnabled {
            setupError = .encryption(.turnOffFirst)
            return
        }
        if tested == nil { await test() }
        guard var account = tested, case .passed = testState else { return }
        account.isEnabled = enable ?? service.account.isEnabled
        let secret: SyncSecret?
        do { secret = try secretToUse() } catch {
            setupError = (error as? SyncSetupError) ?? .missingCredentials
            return
        }
        let saving = revision
        let values = typedHeaderValues
        await perform { try await self.service.save(account, secret: secret, headerValues: values) }
        if setupError == nil {
            // What the user typed while the account was being saved stays in the form.
            if saving == revision {
                loading = true
                password = ""
                secretKey = ""
                for index in headers.indices { headers[index].value = "" }
                loading = false
            }
            let stored = await service.storedCredentials()
            hasStoredSecret = stored != nil
            storedKind = stored?.kind
            storedIdentity = stored?.identity ?? ""
        }
    }

    func perform(_ work: () async throws -> Void) async {
        do {
            try await work()
        } catch {
            setupError = (error as? SyncSetupError) ?? .keychain((error as NSError).localizedDescription)
            askAboutRecoveryKeyIfNeeded()
        }
    }
}
