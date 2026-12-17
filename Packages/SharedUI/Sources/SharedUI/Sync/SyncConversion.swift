import Foundation
import LockKit
import SyncKit

/// Turning the encryption of a vault that is already on a server on or off (`docs/adr/0007-sifrovani-vaultu.md`,
/// "Převod na nové místo"; issue #631). The data are never converted in place: the vault of this Mac is uploaded to a
/// new, empty place (another folder, prefix, bucket or vault of the server), the new place is checked, and only then
/// the account is switched to it. The old place is never changed or deleted.

/// Which way a vault is converted.
public enum EncryptionConversion: String, Sendable, Equatable, Codable, Identifiable {
    /// A readable place to a new encrypted vault.
    case encrypt
    /// An encrypted vault to a new readable place. It makes the data readable for whoever holds the place, so the
    /// password and an explicit confirmation are needed.
    case decrypt

    public var id: Self { self }
}

/// Where a running conversion is.
public struct SyncConversionProgress: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// The synchronization is brought up to date and the new place looked at.
        case checking
        /// `handled` of `total` files were uploaded.
        case uploading
        /// The new place is compared with the vault of this Mac.
        case verifying
        /// The account is being switched to the new place.
        case switching
    }

    public var phase: Phase
    public var handled: Int
    public var total: Int

    public init(phase: Phase, handled: Int = 0, total: Int = 0) {
        self.phase = phase
        self.handled = handled
        self.total = total
    }
}

/// The new place as the user typed it: the connection of the form (kind, address, bucket) and, when they are other
/// than the stored ones, the credentials. The extra HTTP headers of the account are taken over from the old place.
public struct ConversionTarget: Sendable {
    public var account: SyncAccount
    /// The secret of the new place; `nil` keeps the stored one (it must be of the same kind).
    public var secret: SyncSecret?

    public init(account: SyncAccount, secret: SyncSecret? = nil) {
        self.account = account
        self.secret = secret
    }
}

/// Why the synchronization of this Mac is not in the state a conversion needs: the local vault must be a complete copy.
public enum SyncConversionBlocker: Equatable, Sendable {
    /// The synchronization is off, so nothing says the vault is complete.
    case syncOff
    /// No run has ended without a failure yet.
    case notSynchronized
    /// The last run failed (the server, the credentials, the password).
    case failure
    /// Some files could not be transferred.
    case failedFiles
    /// The last run left files for later (they change on the server or wait for a lock): this Mac may hold an older
    /// version of them.
    case deferred
    /// The lock metadata (keys, state, journal) of the last run could not be transferred: a conversion would upload
    /// them stale or incomplete, and locked notes could be left without their key.
    case lockMetadata
    case conflicts
    /// Names that differ only in letter case, or that the server holds in a form that cannot be synchronized.
    case incomplete
}

public enum SyncConversionProblem: Error, Equatable, Sendable {
    case notReady(SyncConversionBlocker)
    /// Encrypting an encrypted account, or decrypting a readable one.
    case wrongDirection
    /// The new place is, or contains, or lies inside the old one.
    case samePlace
    /// The new place holds files (or a vault): a conversion only goes to an empty one.
    case targetNotEmpty
    /// Names over the limit of an encrypted name (paths): nothing was uploaded.
    case namesTooLong([String])
    /// Files that were not uploaded (paths).
    case transferFailed([String])
    /// The new place does not hold what was uploaded.
    case verificationFailed
    /// The new place changed while the vault was uploaded to it.
    case targetChanged
    /// Files that change on the server or wait for a lock could not be uploaded now: try again in a moment.
    case notSettled
    /// The synchronization settings of this vault changed between the preparation and the run.
    case accountChanged
    /// The user did not confirm that the data will be readable on the new place.
    case disclosureNotAcknowledged
    case alreadyRunning
    case cancelled
    /// The new place is on another server than the old one, so the stored credentials are not sent there: they have to be
    /// typed.
    case credentialsRequired
    /// The new place (or the old one) could not be reached or refused.
    case connection(SyncFailure)
}

/// A file the conversion did not carry to the new place, and why.
public struct NotTransferred: Sendable, Equatable, Hashable {
    public enum Reason: Sendable, Equatable, Hashable {
        /// Over the size limit of the synchronization, on this Mac or only on the old server (then it was never
        /// downloaded here, and the new place cannot get it).
        case overSizeLimit
    }

    public var path: String
    public var reason: Reason

    public init(path: String, reason: Reason) {
        self.path = path
        self.reason = reason
    }

    /// The lists of the phases as one: every path once, in order of the phases.
    static func merged(sourceRun: [String], upload: [String]) -> [NotTransferred] {
        var seen = Set<String>()
        return (sourceRun + upload).compactMap { path in
            seen.insert(path).inserted ? NotTransferred(path: path, reason: .overSizeLimit) : nil
        }
    }
}

/// A conversion that failed: why, and how many objects could not be removed from the new place again (the user is told
/// to delete them). The old place and the account are as they were.
public struct SyncConversionError: Error, Equatable, Sendable {
    public var problem: SyncConversionProblem
    public var leftovers: Int
}

/// What a finished conversion tells the user.
public struct ConversionResult: Sendable, Equatable {
    public var direction: EncryptionConversion
    public var fileCount: Int
    /// Everything that was not carried to the new place, from every phase (the synchronization before the conversion, the
    /// local scan, the upload), one entry per path with the reason. Not empty means the old place holds something the new
    /// one does not, which the user must know before deleting the old data.
    public var notTransferred: [NotTransferred]
    /// The place the vault was synchronized with before: its data are still there, unchanged, for the user to delete.
    public var previousPlace: SyncAccount
    /// Decrypting: the key could not be removed from the Keychain (or the shared copy from iCloud Keychain).
    public var keyRemovalFailed: Bool
}

/// A conversion that was checked and is ready to run: the new place is tested and empty, the password is right. It
/// holds the key of the new vault in memory (until it runs, is dropped or the app ends), nothing of it is stored.
public struct PreparedConversion: Sendable {
    public let direction: EncryptionConversion
    /// Encrypting: the recovery key, to be shown once before ``SyncService/runConversion(_:)``.
    public let recoveryKey: RecoveryKey?
    let target: SyncAccount
    let secret: SyncSecret
    let headers: [String: String]
    let newVault: VaultEncryption.NewVault?
    /// Decrypting: the ID of the vault that is left, for the copy of its key in iCloud Keychain.
    let previousVaultID: String?
    /// The account the conversion was prepared for: a run on another one is refused.
    let base: AccountSnapshot
}

extension SyncService {
    /// What stands in the way of a conversion, or `nil` when the synchronization is up to date: on, last run without a
    /// failure, no failed files, conflicts or names left out.
    public var conversionBlocker: SyncConversionBlocker? {
        guard account.isEnabled else { return .syncOff }
        if failure != nil { return .failure }
        if !failedFiles.isEmpty { return .failedFiles }
        if !deferredFiles.isEmpty { return .deferred }
        if !lockMetadataFailures.isEmpty { return .lockMetadata }
        if openConflicts > 0 { return .conflicts }
        if !collisions.isEmpty || listingIssueGroups.contains(where: \.affectsSynchronization) { return .incomplete }
        if lastRun == nil { return .notSynchronized }
        return nil
    }

    /// Whether a conversion is going on. The dialog of the conversion is modal, the buttons that start one are off
    /// meanwhile, and every other change of the account waits for it (``exclusive(_:)``); quitting asks first.
    public var isConverting: Bool { conversion != nil }

    /// Checks a conversion before anything is written: the synchronization is brought up to date and must end well, the
    /// new place is tested and must be empty, and the password is checked (a new one is made when encrypting, the one
    /// of the vault must be right when decrypting). Nothing is written to either server.
    ///
    /// - Parameters:
    ///   - acknowledged: encrypting: the user understands that a lost password cannot be recovered; decrypting: the
    ///     user understands that the data become readable on the new place.
    public func prepareConversion(
        _ direction: EncryptionConversion, to target: ConversionTarget, password: String, acknowledged: Bool
    ) async throws -> PreparedConversion {
        guard conversion == nil else { throw SyncConversionProblem.alreadyRunning }
        try validate(direction, password: password, acknowledged: acknowledged)
        // The account and its credentials as they are now, read together (another window may change them meanwhile): the
        // new place is judged by them, and they are checked again before anything is sent to it.
        let base = try await accountSnapshot()
        var place = target.account
        // What the old place's credentials and extra headers (tokens) hold goes only to the same server.
        let sameServer =
            place.kind == base.account.kind && place.hostKey != nil && place.hostKey == base.account.hostKey
        place.customHeaderNames = place.kind == .webDAV && sameServer ? base.account.customHeaderNames : []
        guard !place.sharesPlace(with: base.account) else { throw SyncConversionProblem.samePlace }
        // The vault of this Mac is the copy that is uploaded: it must be complete.
        try await requireUpToDate()

        let secret = try conversionSecret(for: target, kind: place.kind, sameServer: sameServer, stored: base.secret)
        let headers = try Self.effectiveHeaders(of: place, typed: [:], stored: base.headers)
        try await requireUnchanged(since: base)
        let tested: SyncAccount
        do { tested = try await backend.probe(place, secret: secret, headers: headers) } catch {
            throw SyncConversionProblem.connection(SyncFailure(error))
        }
        let raw = try await newPlace(tested, secret: secret, headers: headers)
        try await requireEmptyPlace(raw)

        switch direction {
        case .encrypt:
            let made = try VaultEncryption.makeVault(password: password, configuration: encryption)
            return PreparedConversion(
                direction: direction, recoveryKey: made.recoveryKey, target: tested, secret: secret, headers: headers,
                newVault: made, previousVaultID: nil, base: base)
        case .decrypt:
            // The right password is the proof that the user may publish the data.
            try await requireUnchanged(since: base)
            let current = try await rawAdapter()
            let state = try await mapped { try await VaultEncryption.inspect(current) }
            guard case .encrypted(let header, _) = state else { throw SyncSetupError.encryption(.serverNotEncrypted) }
            _ = try await mapped {
                try await VaultEncryption.unlock(current, password: password, configuration: encryption)
            }
            return PreparedConversion(
                direction: direction, recoveryKey: nil, target: tested, secret: secret, headers: headers,
                newVault: nil, previousVaultID: header.vaultID, base: base)
        }
    }

    /// Uploads the vault to the new place, verifies it and switches the account to it. Until the very end the account is
    /// the old one: a failure or ``cancelConversion()`` removes what was written to the new place (the places that could
    /// not be cleaned are counted in ``SyncConversionError/leftovers``) and nothing else changes. The synchronization
    /// stops for the time of the conversion and goes on with the new place after it.
    public func runConversion(_ prepared: PreparedConversion) async throws -> ConversionResult {
        guard conversion == nil else { throw SyncConversionProblem.alreadyRunning }
        // The app is quitting: no new conversion starts while the running ones are being cancelled.
        guard !Self.isTerminating else { throw SyncConversionError(problem: .cancelled, leftovers: 0) }
        conversion = SyncConversionProgress(phase: .checking)
        // Reports of an earlier conversion that arrive late, and its numbers, do not count for this one.
        conversionRunID += 1
        conversionSequence = 0
        let task = Task { try await self.performConversion(prepared) }
        conversionTask = task
        defer {
            conversionTask = nil
            conversion = nil
        }
        return try await task.value
    }

    /// Stops a running conversion; ``runConversion(_:)`` then ends with ``SyncConversionProblem/cancelled``.
    public func cancelConversion() {
        conversionTask?.cancel()
    }

    // MARK: Internals

    /// The direction fits the account and the user typed what it needs, before anything is looked at.
    private func validate(_ direction: EncryptionConversion, password: String, acknowledged: Bool) throws {
        switch direction {
        case .encrypt:
            guard !account.isEncrypted else { throw SyncConversionProblem.wrongDirection }
            guard SyncEncryptionPassword.isAcceptable(password) else { throw SyncSetupError.encryption(.weakPassword) }
            guard acknowledged else { throw SyncSetupError.encryption(.lossNotAcknowledged) }
        case .decrypt:
            guard account.isEncrypted else { throw SyncConversionProblem.wrongDirection }
            guard !password.isEmpty else { throw SyncSetupError.encryption(.wrongPassword) }
            guard acknowledged else { throw SyncConversionProblem.disclosureNotAcknowledged }
        }
    }

    private func performConversion(_ prepared: PreparedConversion) async throws -> ConversionResult {
        // Brought up to date once more: what other devices wrote since the preparation is in the copy.
        do { try await requireUpToDate() } catch {
            throw SyncConversionError(problem: Self.problem(for: error), leftovers: 0)
        }
        if Task.isCancelled { throw SyncConversionError(problem: .cancelled, leftovers: 0) }
        return try await exclusive {
            await quiesce()
            defer { resume() }
            return try await convertVault(prepared)
        }
    }

    private func convertVault(_ prepared: PreparedConversion) async throws -> ConversionResult {
        // The whole identity of the old place (account, credentials, headers, encryption) is what it was when the
        // conversion was prepared: another window may have changed any of it meanwhile, and the synchronization that
        // ran before this point used the new values. Nothing is written otherwise. (This runs under `exclusive`.)
        do {
            guard try await readSnapshot().matches(prepared.base) else { throw SyncConversionProblem.accountChanged }
        } catch {
            throw SyncConversionError(problem: Self.problem(for: error), leftovers: 0)
        }
        let raw: any SyncAdapter
        let old: any SyncAdapter
        do {
            raw = try await backend.makeAdapter(
                account: prepared.target, secret: prepared.secret, headers: prepared.headers)
            old = try await rawAdapter()
        } catch {
            throw SyncConversionError(problem: Self.problem(for: error), leftovers: 0)
        }
        // From here on something may be written to the new place: the notice says so if the app ends meanwhile, and the
        // place remembers what was written, so that a failure removes that and nothing else.
        let place = ConversionPlace(raw)
        backend.saveConversionNotice(
            InterruptedConversion(direction: prepared.direction, address: prepared.target.address, date: clock()),
            vault: vault.id)
        // The notice stays when something could not be removed from the new place: the next start tells the user.
        var leftoverCount = 0
        defer { if leftoverCount == 0 { backend.clearConversionNotice(vault: vault.id) } }
        var uploaded: ConvertedVault?
        do {
            try await requireNotInside(old, writing: place)
            let destination: any SyncAdapter
            switch prepared.direction {
            case .encrypt:
                guard let made = prepared.newVault else { throw SyncConversionProblem.wrongDirection }
                destination = try await VaultEncryption.create(
                    on: place.adapter, vault: made, configuration: encryption
                )
                .adapter
                try await requireDistinct(place, from: old)
            case .decrypt:
                destination = PlaintextGuardAdapter(place.adapter)
            }
            let sequencer = ProgressSequencer()
            let run = conversionRunID
            uploaded = try await backend.convert(
                vault: vault, to: destination, target: prepared.target, principal: prepared.secret.identity,
                progress: { [weak self] progress in
                    let sequence = sequencer.next()
                    Task { @MainActor in self?.report(progress, sequence: sequence, run: run) }
                })
            // A new place that is the old one under another name (an alias) shows the written objects in the old one.
            try await requireDistinct(place, from: old)
            try Task.checkCancellation()
            conversion = SyncConversionProgress(phase: .switching)
            let previous = account
            // What the synchronization before the conversion left out is read now: switching the account clears it.
            let notTransferred = NotTransferred.merged(
                sourceRun: skippedFiles, upload: uploaded?.outcome.skipped ?? [])
            try await switchAccount(to: prepared, previous: previous)
            uploaded?.adopt()
            // The account is switched: nothing is interrupted any more, whatever happens next.
            backend.clearConversionNotice(vault: vault.id)
            var keysRemoved = true
            if prepared.direction == .decrypt { keysRemoved = await forgetKeysOfLeftVault(prepared) }
            return ConversionResult(
                direction: prepared.direction, fileCount: uploaded?.outcome.fileCount ?? 0,
                notTransferred: notTransferred, previousPlace: previous, keyRemovalFailed: !keysRemoved)
        } catch {
            // Only what this conversion wrote goes: when the new place turned out not to be empty (another Mac was
            // first), nothing was written and whatever is there stays.
            let leftovers = await abandon(place, uploaded)
            leftoverCount = leftovers.count
            throw SyncConversionError(problem: Self.problem(for: error), leftovers: leftovers.count)
        }
    }

    /// The new place is given up: its state is dropped and what the conversion wrote to it removed. Returns what stays.
    private func abandon(_ place: ConversionPlace, _ uploaded: ConvertedVault?) async -> [String] {
        uploaded?.discard()
        guard place.hasWritten else { return [] }
        return await place.clean()
    }

    /// A marker with a name nobody else has is written to the new place and looked for in the listing of the old one, by
    /// its name wherever it lies: a new place that is the old folder under another path (a Nextcloud `webdav` and
    /// `dav/files`), nested in it or reached by another name shows up there. The marker is removed again at once, before
    /// anything else is written.
    private func requireNotInside(_ old: any SyncAdapter, writing place: ConversionPlace) async throws {
        // The name the synchronization ignores (`.note62/*.tmp`), so that a marker that lies in the old vault for a
        // moment (or for good after a crash) is not taken to the other devices; a server that refuses a write there
        // (`note62d` hides `.note62`) gets a plain name instead.
        let unique = "n62-conversion-\(UUID().uuidString.lowercased()).tmp"
        var name = ".note62/" + unique
        do {
            _ = try await place.adapter.write(name, data: Data("marker".utf8), condition: .createOnly)
        } catch SyncAdapterError.rejected {
            name = unique
            _ = try await place.adapter.write(name, data: Data("marker".utf8), condition: .createOnly)
        }
        var seen = false
        do {
            seen = try await old.list(since: nil).entries.contains { $0.path == name || $0.path.hasSuffix("/" + name) }
        } catch {
            _ = await place.removeIfOurs(name)
            throw error
        }
        // By the rule of every cleaning: a marker that cannot be proved ours stays, and the place is not what it was.
        guard await place.removeIfOurs(name) else { throw SyncConversionProblem.targetChanged }
        if seen { throw SyncConversionProblem.samePlace }
    }

    /// The objects the conversion wrote do not exist in the old place: a new address that leads to the old folder (another
    /// path of the same server, an IP address for a name) would put them there.
    private func requireDistinct(_ place: ConversionPlace, from old: any SyncAdapter) async throws {
        for path in place.sample(10) {
            guard try await old.stat(path) == nil else { throw SyncConversionProblem.samePlace }
        }
    }

    /// The synchronization is on and a run that began after this call ended without a failure and left nothing out:
    /// the vault of this Mac is a complete copy. A run that was going on when this was called does not count, it may have
    /// listed the server before the latest change.
    private func requireUpToDate() async throws {
        var fresh = false
        for _ in 0..<3 where !fresh {
            let before = runCount
            await syncNow()
            fresh = runCount > before && lastCompletedRun == runCount && !isRunning
        }
        if let blocker = conversionBlocker { throw SyncConversionProblem.notReady(blocker) }
        if !fresh { throw SyncConversionProblem.notReady(.notSynchronized) }
    }

    func report(_ progress: VaultConversion.Progress, sequence: Int, run: Int) {
        // The hops to the main actor may arrive in another order than the engine reported them.
        guard run == conversionRunID, conversion != nil, conversion?.phase != .switching, sequence > conversionSequence
        else { return }
        conversionSequence = sequence
        let phase: SyncConversionProgress.Phase =
            switch progress.phase {
            case .preparing: .checking
            case .uploading: .uploading
            case .verifying: .verifying
            }
        conversion = SyncConversionProgress(phase: phase, handled: progress.handled, total: progress.total)
    }

    /// Saves the key, the secrets and the account of the new place together, or none of them. The key of the new vault
    /// is stored first (the old account is readable and does not use it), the account last; a failure puts back what was
    /// replaced.
    private func switchAccount(to prepared: PreparedConversion, previous: SyncAccount) async throws {
        let previousSecret: SyncSecret?
        do { previousSecret = try await credentials.secret(for: vault.id) } catch { throw Self.keychain(error) }
        let previousHeaders: [String: String]
        do { previousHeaders = try await credentials.headerValues(for: vault.id) } catch { throw Self.keychain(error) }

        var updated = prepared.target
        updated.isEnabled = true
        updated.isEncrypted = prepared.direction == .encrypt
        updated.recoveryKeyPending = false

        if let key = prepared.newVault?.key {
            do { try await keys.saveKey(key, account: keyAccount) } catch { throw Self.keychain(error) }
        }
        func undoKey() async {
            if prepared.newVault != nil { try? await keys.removeKey(account: keyAccount) }
        }
        let changesSecret = previousSecret != prepared.secret
        if changesSecret {
            do { try await credentials.setSecret(prepared.secret, for: vault.id) } catch {
                await undoKey()
                throw Self.keychain(error)
            }
        }
        if prepared.headers != previousHeaders {
            do { try await credentials.setHeaderValues(prepared.headers, for: vault.id) } catch {
                if changesSecret { await restore(previousSecret) }
                await undoKey()
                throw Self.keychain(error)
            }
        }
        do {
            try accounts.save(updated, vault: vault.id)
        } catch {
            if changesSecret { await restore(previousSecret) }
            if prepared.headers != previousHeaders { await restoreHeaders(previousHeaders) }
            await undoKey()
            throw error
        }
        if changesSecret { secretsUntrusted = false }
        account = updated
        clearState()
    }

    /// Decrypting: the key of the vault that was left goes from the Keychain, and the copy in iCloud Keychain too.
    /// `false` when either could not be removed (the data of that vault are still encrypted at the old place; the key
    /// is of no use to this account any more).
    private func forgetKeysOfLeftVault(_ prepared: PreparedConversion) async -> Bool {
        var removed = true
        do { try await keys.removeKey(account: keyAccount) } catch { removed = false }
        if let store = sharingStore, let vaultID = prepared.previousVaultID {
            do { try await store.removeSharedKey(vaultID: vaultID) } catch { removed = false }
        }
        return removed
    }

    /// The account, its credentials and its extra headers, read in one go (no change of the account runs meanwhile).
    private func accountSnapshot() async throws -> AccountSnapshot {
        try await exclusive { try await readSnapshot() }
    }

    /// The same without waiting for the other changes of the account: for the code that already runs under
    /// ``exclusive(_:)``.
    private func readSnapshot() async throws -> AccountSnapshot {
        let secret: SyncSecret?
        do { secret = try await credentials.secret(for: vault.id) } catch { throw Self.keychain(error) }
        let headers: [String: String]
        do { headers = try await credentials.headerValues(for: vault.id) } catch { throw Self.keychain(error) }
        return AccountSnapshot(account: account, secret: secret, headers: headers)
    }

    /// Nothing of the account or its credentials changed since `snapshot` (another window saved another server).
    private func requireUnchanged(since snapshot: AccountSnapshot) async throws {
        let now = try await accountSnapshot()
        guard now.matches(snapshot) else { throw SyncConversionProblem.accountChanged }
    }

    private func conversionSecret(
        for target: ConversionTarget, kind: SyncAdapterKind, sameServer: Bool, stored: SyncSecret?
    ) throws -> SyncSecret {
        if let typed = target.secret {
            guard typed.kind == kind else { throw SyncSetupError.missingCredentials }
            return typed
        }
        // The stored credentials of the old place are not sent to another server.
        guard sameServer else { throw SyncConversionProblem.credentialsRequired }
        guard let stored, stored.kind == kind else { throw SyncSetupError.missingCredentials }
        return stored
    }

    private func newPlace(
        _ tested: SyncAccount, secret: SyncSecret, headers: [String: String]
    ) async throws -> any SyncAdapter {
        do { return try await backend.makeAdapter(account: tested, secret: secret, headers: headers) } catch {
            throw Self.problem(for: error)
        }
    }

    /// Nothing in the new place (no file, no vault), looked at through the raw adapter; nothing is written.
    private func requireEmptyPlace(_ raw: any SyncAdapter) async throws {
        do {
            guard case .plain(isEmpty: true) = try await VaultEncryption.inspect(raw) else {
                throw SyncConversionProblem.targetNotEmpty
            }
        } catch let problem as SyncConversionProblem {
            throw problem
        } catch {
            throw SyncConversionProblem.connection(SyncFailure(error))
        }
    }

    static func problem(for error: any Error) -> SyncConversionProblem {
        switch error {
        case let problem as SyncConversionProblem: return problem
        case is CancellationError: return .cancelled
        case let failure as VaultConversion.Failure:
            switch failure {
            case .destinationNotEmpty: return .targetNotEmpty
            case .namesTooLong(let names): return .namesTooLong(names)
            case .transferFailed(let failed): return .transferFailed(failed.map(\.path))
            case .unexpectedChanges: return .targetChanged
            case .notSettled: return .notSettled
            case .verificationFailed: return .verificationFailed
            }
        case let error as VaultEncryptionError:
            switch error {
            case .remoteNotEmpty, .alreadyEncrypted, .remoteIsEncrypted: return .targetNotEmpty
            default: return .connection(SyncFailure(error))
            }
        default: return .connection(SyncFailure(error))
        }
    }
}
