import Foundation
import SyncKit

/// Numbers what the engine reports, in the order it reports it.
final class ProgressSequencer: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int {
        lock.withLock {
            value += 1; return value
        }
    }
}

/// A conversion that was going on when the app ended (a crash, quitting): something may be left at the new place.
public struct InterruptedConversion: Codable, Equatable, Sendable {
    public var direction: EncryptionConversion
    /// The address of the new place (no secret).
    public var address: String
    public var date: Date

    public init(direction: EncryptionConversion, address: String, date: Date) {
        self.direction = direction
        self.address = address
        self.date = date
    }
}

extension SyncService {
    /// The notice of an interrupted conversion is read; the user has been told.
    public func dismissInterruptedConversion() {
        backend.clearConversionNotice(vault: vault.id)
        interruptedConversion = nil
    }

    /// Whether a conversion runs in any vault of the app (quitting would cancel it).
    public static var isAnyConversionRunning: Bool { sharedServices.contains { $0.isConverting } }

    /// Whether a running conversion is switching the account (it cannot be cancelled any more, and ends in a moment).
    public static var isAnyConversionSwitching: Bool { sharedServices.contains { $0.conversion?.phase == .switching } }

    /// Whether a conversion runs that can still be cancelled (it is not switching the account).
    public static var isAnyConversionCancellable: Bool {
        sharedServices.contains { $0.isConverting && $0.conversion?.phase != .switching }
    }

    /// The app is quitting (``cancelAllConversions()`` was called): no conversion starts any more.
    static var isTerminating = false

    /// Cancels the conversions that can still be cancelled (quitting the app) and lets no new one start.
    public static func cancelAllConversions() {
        isTerminating = true
        for service in sharedServices where service.isConverting && service.conversion?.phase != .switching {
            service.cancelConversion()
        }
    }

    /// Waits until no conversion runs (they clean up the new place when cancelled), at most `seconds`.
    public static func waitForConversionsToEnd(seconds: Double) async {
        let deadline = Date().addingTimeInterval(seconds)
        while isAnyConversionRunning, Date() < deadline { try? await Task.sleep(for: .milliseconds(100)) }
    }
}

/// The identity of the old place, read together: the account, the credentials, the values of the extra headers. It is
/// compared as a whole by one function, so that nothing that decides where the files go and as whom is left out.
struct AccountSnapshot {
    let account: SyncAccount
    let secret: SyncSecret?
    let headers: [String: String]

    /// Everything that affects the connection is the same (``SyncAccount/sameIdentity(as:)``, the credentials and the
    /// header values).
    func matches(_ other: AccountSnapshot) -> Bool {
        account.sameIdentity(as: other.account) && secret == other.secret && headers == other.headers
    }
}
