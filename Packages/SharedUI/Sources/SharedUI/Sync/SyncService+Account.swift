import Foundation
import SyncKit
import VaultKit

extension SyncService {
    // MARK: Account

    /// Tests the connection of `draft` with the capability probe (it needs about 15 requests and a second or two).
    /// Nothing is stored. Without `secret` the one in the Keychain is used.
    public func testConnection(
        _ draft: SyncAccount, secret: SyncSecret?, headerValues: [String: String] = [:]
    ) async throws -> SyncAccount {
        let used: SyncSecret
        if let secret {
            used = secret
        } else {
            do {
                guard let stored = try await credentials.secret(for: vault.id) else {
                    throw SyncSetupError.missingCredentials
                }
                used = stored
            } catch let error as SyncSetupError {
                throw error
            } catch {
                throw Self.keychain(error)
            }
        }
        let stored: [String: String]
        do { stored = try await credentials.headerValues(for: vault.id) } catch { throw Self.keychain(error) }
        let headers = try Self.effectiveHeaders(of: draft, typed: headerValues, stored: stored)
        return try await backend.probe(draft, secret: used, headers: headers)
    }

    /// The values of the headers of `account`: what was typed, else what is stored. A name without a value, a name
    /// that is not allowed and a value that is not valid are errors (the names only, never a value).
    static func effectiveHeaders(
        of account: SyncAccount, typed: [String: String], stored: [String: String]
    ) throws -> [String: String] {
        do { try CustomHeaders.validate(names: account.customHeaderNames) } catch let problem as CustomHeaders.Problem {
            throw SyncSetupError.header(problem)
        }
        var result: [String: String] = [:]
        for name in account.customHeaderNames {
            let typedValue = typed[name].flatMap { $0.isEmpty ? nil : $0 }
            let value = typedValue ?? stored[name] ?? ""
            do {
                try CustomHeaders.validate(name: name, value: value)
            } catch let problem as CustomHeaders.Problem {
                throw SyncSetupError.header(problem)
            }
            result[name] = typedValue ?? stored[name]
        }
        return result
    }

    /// What is in the Keychain for this vault: the kind of the account and the user name or access key ID (never
    /// the secret part).
    public func storedCredentials() async -> (kind: SyncAdapterKind, identity: String)? {
        switch try? await credentials.secret(for: vault.id) {
        case .webDAV(let user, _)?: (.webDAV, user)
        case .s3(let key, _)?: (.s3, key)
        case nil: nil
        }
    }

    /// Stores the account and, when given, the secrets. A changed connection drops the test result and turns the
    /// synchronization off: it has to be tested again before it runs. When the account cannot be written, the
    /// secrets that were replaced for it are put back.
    public func save(_ new: SyncAccount, secret: SyncSecret?, headerValues: [String: String] = [:]) async throws {
        try await exclusive {
            var updated = try carryingEncryption(of: account, into: new)
            // Without the result of a test of this connection the synchronization cannot run.
            if !updated.isTested { updated.isEnabled = false }
            // The run that is going works with the old server: it has to be over before the secrets change, or it
            // could send the new password there.
            await quiesce()
            defer { resume() }
            let previous: SyncSecret?
            do { previous = try await credentials.secret(for: vault.id) } catch { throw Self.keychain(error) }
            let previousHeaders: [String: String]
            do { previousHeaders = try await credentials.headerValues(for: vault.id) } catch {
                throw Self.keychain(error)
            }
            let headers = try Self.effectiveHeaders(of: updated, typed: headerValues, stored: previousHeaders)
            if updated.isEnabled {
                guard let effective = secret ?? previous, effective.kind == updated.kind else {
                    throw SyncSetupError.missingCredentials
                }
            }
            if let secret {
                do { try await credentials.setSecret(secret, for: vault.id) } catch { throw Self.keychain(error) }
            }
            if headers != previousHeaders {
                do { try await credentials.setHeaderValues(headers, for: vault.id) } catch {
                    if secret != nil { await restore(previous) }
                    throw Self.keychain(error)
                }
            }
            do {
                try accounts.save(updated, vault: vault.id)
            } catch {
                if secret != nil { await restore(previous) }
                if headers != previousHeaders { await restoreHeaders(previousHeaders) }
                throw error
            }
            if secret != nil { secretsUntrusted = false }
            // Another server is another vault: the key of the old one is of no use there (and nobody's business).
            if account.isEncrypted && !updated.sameConnection(as: account) {
                try? await keys.removeKey(account: AdapterPreparation.keyAccount(vault.id))
            }
            account = updated
            // What the popover would show belongs to the old connection.
            clearState()
        }
    }

    /// `new` with the encryption state of the stored account. Encryption is a property of the server, set only by the
    /// operations of ``enableEncryption(password:)`` and its siblings: a form never switches it on or off. The
    /// unconfirmed recovery key belongs to the vault of this server (another server starts without it), and an
    /// account that waits for the decision about it is not switched on.
    private func carryingEncryption(of stored: SyncAccount, into new: SyncAccount) throws -> SyncAccount {
        var updated = new
        updated.isEncrypted = stored.isEncrypted
        updated.recoveryKeyPending = new.sameConnection(as: stored) && stored.recoveryKeyPending
        // A first download that goes on stays one; another place starts without it.
        updated.initialDownloadPending = new.sameConnection(as: stored) && stored.initialDownloadPending
        if updated.isEnabled, updated.recoveryKeyPending {
            throw SyncSetupError.encryption(.recoveryKeyNotConfirmed)
        }
        return updated
    }

    /// Puts the secrets back after a failed save; when the Keychain refuses that too, nothing runs until the next
    /// save, because the account and the secrets would not match.
    func restore(_ previous: SyncSecret?) async {
        do {
            if let previous {
                try await credentials.setSecret(previous, for: vault.id)
            } else {
                try await credentials.removeSecret(for: vault.id)
            }
        } catch {
            secretsUntrusted = true
            failure = SyncFailure(kind: .other, detail: "secrets")
        }
    }

    func restoreHeaders(_ previous: [String: String]) async {
        do {
            try await credentials.setHeaderValues(previous, for: vault.id)
        } catch {
            secretsUntrusted = true
            failure = SyncFailure(kind: .other, detail: "secrets")
        }
    }

    /// Turns the synchronization of this vault on or off. Turning it on needs a tested connection and secrets.
    public func setEnabled(_ on: Bool) async throws {
        try await exclusive {
            guard on != account.isEnabled else { return }
            if on {
                // The service decides, not a form: a vault whose recovery key may never have been saved does not go on.
                guard !account.recoveryKeyPending else { throw SyncSetupError.encryption(.recoveryKeyNotConfirmed) }
                guard account.isTested else { throw SyncSetupError.notTested }
                let stored: SyncSecret?
                do { stored = try await credentials.secret(for: vault.id) } catch { throw Self.keychain(error) }
                guard let stored, stored.kind == account.kind else { throw SyncSetupError.missingCredentials }
            }
            await quiesce()
            defer { resume() }
            try applyEnabled(on)
        }
    }

    func applyEnabled(_ on: Bool) throws {
        var updated = account
        updated.isEnabled = on
        try accounts.save(updated, vault: vault.id)
        account = updated
        if !on { clearState() }
    }

    /// Forgets the secrets of this vault in the Keychain and turns the synchronization off.
    public func removeCredentials() async throws {
        try await exclusive {
            await quiesce()
            defer { resume() }
            if account.isEnabled { try applyEnabled(false) }
            do { try await credentials.removeSecret(for: vault.id) } catch { throw Self.keychain(error) }
            // The values of the extra headers are secrets as well, and a name without a value is of no use.
            do { try await credentials.setHeaderValues([:], for: vault.id) } catch { throw Self.keychain(error) }
            // Forgetting the account forgets the key: encrypted data on the server stay encrypted, and an account set up
            // again starts from what the server holds. This is also the only way to stop encrypting (nothing is
            // converted: the server is not touched).
            do { try await keys.removeKey(account: AdapterPreparation.keyAccount(vault.id)) } catch {
                throw Self.keychain(error)
            }
            if !account.customHeaderNames.isEmpty || account.isEncrypted || account.recoveryKeyPending {
                var updated = account
                updated.customHeaderNames = []
                updated.isEncrypted = false
                updated.recoveryKeyPending = false
                updated.forgetProbe()
                try accounts.save(updated, vault: vault.id)
                account = updated
            }
        }
    }

    private static func rank(_ protection: SyncProtection?) -> Int {
        switch protection {
        case .full?: 2
        case .partial?: 1
        case .none?, nil: 0
        }
    }

    /// Starts ``refreshProbeIfStale()`` unless it is going on already.
    func refreshProbeInBackground() {
        guard started, account.isEnabled, account.kind == .webDAV, !reprobing, !secretsUntrusted,
            let tested = account.testedAt,
            clock().timeIntervalSince(tested) >= schedule.reprobeAfter.seconds
        else { return }
        reprobing = true
        // Not while the run of the start is going: the probe writes to the server and takes seconds.
        let running = runTask
        Task { [weak self] in
            await running?.value
            await self?.refreshProbeIfStale()
            self?.reprobing = false
        }
    }

    /// Measures the server of a WebDAV account again when the last test is old (``SyncSchedule/reprobeAfter``), so a
    /// server that learned something since (the notifications of `note62d`, folder ETags that follow every change)
    /// is used as it is now. The test does not touch the account otherwise; a failure (offline, a refused login)
    /// keeps the profile that is stored and tries again at the next start or return to the foreground.
    func refreshProbeIfStale() async {
        guard let tested = account.testedAt else { return }
        let current = generation
        // What the probe sends is read in one go and only while no change of the account or the secrets is going on:
        // the secrets of a new account are never sent to the server of the old one, and the other way round.
        let input = try? await exclusive { () -> ProbeInput? in
            guard started, !secretsUntrusted, generation == current, account.testedAt == tested,
                let secret = try await credentials.secret(for: vault.id)
            else { return nil }
            let stored = try await credentials.headerValues(for: vault.id)
            return ProbeInput(
                account: account, secret: secret,
                headers: try Self.effectiveHeaders(of: account, typed: [:], stored: stored))
        }
        guard let input = input.flatMap({ $0 }), case let before = input.account,
            let fresh = try? await backend.probe(before, secret: input.secret, headers: input.headers), fresh.isTested
        else { return }
        try? await exclusive {
            // Another change of the account or a stop came meanwhile: what was measured may not belong to it.
            guard started, generation == current, account.sameConnection(as: before), account.testedAt == tested
            else { return }
            await quiesce()
            defer { resume() }
            // A server that suddenly protects less is more likely a passing failure than a change: the first
            // measurement of that kind is not believed, the second in a row is.
            if Self.rank(fresh.protection) < Self.rank(account.protection) && !reprobeDowngradeSeen {
                reprobeDowngradeSeen = true
                return
            }
            reprobeDowngradeSeen = false
            var updated = account
            updated.webDAVProfile = fresh.webDAVProfile
            updated.protection = fresh.protection
            updated.testedAt = fresh.testedAt
            try accounts.save(updated, vault: vault.id)
            account = updated
        }
    }

    static func keychain(_ error: any Error) -> SyncSetupError {
        (error as? SyncSetupError) ?? .keychain((error as NSError).localizedDescription)
    }
}

/// What a probe is sent with: read in one go, so that it belongs to one state of the account.
private struct ProbeInput {
    let account: SyncAccount
    let secret: SyncSecret
    let headers: [String: String]
}
