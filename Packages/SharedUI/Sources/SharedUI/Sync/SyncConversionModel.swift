import Foundation
import LockKit
import Observation
import SyncKit

/// The dialog that turns the encryption of the vault on or off by converting it to a new place (`docs/06-sync.md`,
/// ADR 0007, issue #631): where the new place is, the password, the recovery key shown before anything is written,
/// the progress and what the user has to do afterwards. The logic is in ``SyncService``; this only drives its steps.
@MainActor
@Observable
public final class SyncConversionModel {
    public enum Step: Equatable {
        /// The new place and the password are typed.
        case form
        /// The new vault is made but nothing is written yet: the recovery key is shown once (encrypting only).
        case recoveryKey(RecoveryKey)
        /// The vault is being uploaded and checked; ``SyncService/conversion`` says where it is.
        case running
        /// The account is on the new place.
        case done(ConversionResult)
    }

    public let service: SyncService
    public let direction: EncryptionConversion
    public private(set) var step: Step = .form
    /// What the last action failed with: the encryption (a weak or wrong password), the connection, the new place.
    public internal(set) var setupError: SyncSetupError?
    public internal(set) var problem: SyncConversionProblem?
    /// Objects that stay in the new place after a failure (they could not be removed again): the user deletes them.
    public internal(set) var leftovers = 0
    /// A step is going on (the buttons wait).
    public private(set) var isWorking = false
    /// The last conversion was stopped because the app was left in the background for longer than the system allows.
    public private(set) var wasInterrupted = false
    /// Set where the system suspends apps (iOS).
    @ObservationIgnored public var keepAlive: ConversionKeepAlive?
    @ObservationIgnored private var isInBackground = false

    public var kind: SyncAdapterKind
    public var webDAVURL = ""
    public var user = ""
    public var password = ""
    public var s3Endpoint = ""
    public var s3Region = ""
    public var s3Bucket = ""
    public var s3Prefix = ""
    public var s3PathStyle = true
    public var accessKeyID = ""
    public var secretKey = ""
    /// The password of the vault: a new one when encrypting, the current one when decrypting.
    public var vaultPassword = ""
    public var vaultPasswordRepeat = ""
    /// Encrypting: a lost password cannot be recovered. Decrypting: the data become readable on the new place.
    public var acknowledged = false
    @ObservationIgnored private var prepared: PreparedConversion?
    /// The dialog was closed while the preparation ran: nothing may be converted then.
    @ObservationIgnored private var cancelledWhilePreparing = false

    public init(service: SyncService, direction: EncryptionConversion) {
        self.service = service
        self.direction = direction
        let account = service.account
        kind = account.kind
        s3Endpoint = account.s3Endpoint
        s3Region = account.s3Region
        s3PathStyle = account.s3PathStyle
        // The new place is typed from the old one, so that only what differs has to be changed.
        webDAVURL = account.webDAVURL
        s3Bucket = account.s3Bucket
        s3Prefix = account.s3Prefix
    }

    /// Why the synchronization is not in the state a conversion needs (shown instead of the form), or `nil`.
    public var blocker: SyncConversionBlocker? { service.conversionBlocker }

    private var draft: SyncAccount {
        SyncAccount(
            kind: kind, isEnabled: true, webDAVURL: webDAVURL, s3Endpoint: s3Endpoint, s3Region: s3Region,
            s3Bucket: s3Bucket, s3Prefix: s3Prefix, s3PathStyle: s3PathStyle)
    }

    /// Whether the form has an address (the rest is checked by the service).
    public var canSubmit: Bool {
        guard !isWorking, !vaultPassword.isEmpty else { return false }
        if direction == .encrypt, vaultPasswordRepeat.isEmpty { return false }
        switch kind {
        case .webDAV: return !webDAVURL.trimmingCharacters(in: .whitespaces).isEmpty
        case .s3: return !s3Bucket.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    /// The credentials typed for the new place, `nil` for the stored ones. Half of them is an error.
    private func typedSecret() throws -> SyncSecret? {
        let identity = kind == .webDAV ? user : accessKeyID
        let secret = kind == .webDAV ? password : secretKey
        if identity.isEmpty && secret.isEmpty { return nil }
        guard !identity.isEmpty, !secret.isEmpty else { throw SyncSetupError.missingCredentials }
        return kind == .webDAV
            ? .webDAV(user: identity, password: secret) : .s3(accessKeyID: identity, secretAccessKey: secret)
    }

    /// Checks everything and, when encrypting, makes the vault and shows the recovery key; when decrypting, goes on
    /// to the conversion. Nothing is written to a server before the recovery key is confirmed.
    public func submit() async {
        guard !isWorking, case .form = step else { return }
        clearErrors()
        cancelledWhilePreparing = false
        isWorking = true
        defer { isWorking = false }
        do {
            if direction == .encrypt, vaultPassword != vaultPasswordRepeat {
                throw SyncSetupError.encryption(.passwordsDiffer)
            }
            let target = ConversionTarget(account: draft, secret: try typedSecret())
            let ready = try await service.prepareConversion(
                direction, to: target, password: vaultPassword, acknowledged: acknowledged)
            // Closed (Cancel, Esc) while the preparation ran: the window is gone, so nothing may be written.
            guard !cancelledWhilePreparing else {
                prepared = nil
                problem = .cancelled
                return
            }
            prepared = ready
            if let recovery = ready.recoveryKey {
                step = .recoveryKey(recovery)
            } else {
                await run(ready)
            }
        } catch {
            record(error)
        }
    }

    /// The user wrote the recovery key down: the vault is uploaded to the new place.
    public func confirmRecoveryKeySaved() async {
        guard !isWorking, case .recoveryKey = step, let ready = prepared else { return }
        clearErrors()
        isWorking = true
        defer { isWorking = false }
        await run(ready)
    }

    /// Back to the form from the recovery key (nothing was written), or stops a conversion that runs.
    public func cancel() {
        switch step {
        case .running: service.cancelConversion()
        case .recoveryKey:
            prepared = nil
            step = .form
        case .form: if isWorking { cancelledWhilePreparing = true }
        case .done: break
        }
    }

    /// The app went to the background: without time from the system the conversion is stopped at once.
    public func appDidEnterBackground() {
        isInBackground = true
        if keepAlive?.isRefused == true { interrupt() }
    }

    public func appDidLeaveBackground() {
        isInBackground = false
    }

    /// The time in the background is up. A switch of the account that has started ends by itself in a moment.
    private func interrupt() {
        guard case .running = step, service.conversion?.phase != .switching else { return }
        wasInterrupted = true
        service.cancelConversion()
    }

    /// The passwords are not kept after the dialog ends (also not the key of the new vault in the prepared conversion).
    public func finish() {
        prepared = nil
        vaultPassword = ""
        vaultPasswordRepeat = ""
        password = ""
        secretKey = ""
    }

    private func run(_ ready: PreparedConversion) async {
        step = .running
        keepAlive?.begin { [weak self] in self?.interrupt() }
        defer { keepAlive?.end() }
        // The app left while the conversion was prepared and there is no time for it: nothing is started.
        if isInBackground, keepAlive?.isRefused == true {
            prepared = nil
            step = .form
            wasInterrupted = true
            problem = .cancelled
            return
        }
        do {
            let result = try await service.runConversion(ready)
            prepared = nil
            finish()
            step = .done(result)
        } catch {
            // Back where the user can change the place (or try again): the account is the old one.
            prepared = nil
            step = .form
            record(error)
            // However the cancelled request ended (the network reports it in its own way), it was the interruption.
            if wasInterrupted { problem = .cancelled }
        }
    }

    private func clearErrors() {
        wasInterrupted = false
        setupError = nil
        problem = nil
        leftovers = 0
    }

    private func record(_ error: any Error) {
        switch error {
        case let error as SyncConversionError:
            problem = error.problem
            leftovers = error.leftovers
        case let error as SyncConversionProblem: problem = error
        case let error as SyncSetupError: setupError = error
        case is CancellationError: problem = .cancelled
        default: setupError = .keychain((error as NSError).localizedDescription)
        }
    }
}
