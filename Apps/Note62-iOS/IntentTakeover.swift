import SharedUI
import SwiftUI
import VaultKit

/// Writes what shortcuts left while the device was locked (docs/10): when a window opens its vault or becomes active,
/// when the device is unlocked and in the background refresh. One intake for the whole app, so nothing is written twice.
@MainActor
enum IntentTakeover {
    private static let mailbox = IntentRecordMailbox.shared()
    private static let intake = mailbox.map { IntentRecordIntake(mailbox: $0) }

    /// Leaves `text` for later.
    /// - Throws: ``NoteIntentFailure/deviceLocked`` when there is no place for it (a build without the App Group).
    static func leave(_ kind: IntentRecord.Kind, _ text: String, vault: UUID) throws {
        do {
            guard let mailbox else { throw NoteIntentFailure.deviceLocked }
            try mailbox.submit(IntentRecord(vaultID: vault, kind: kind, text: text))
        } catch {
            throw NoteIntentError(failure: .deviceLocked)
        }
    }

    static func run() async {
        guard let intake, UIApplication.shared.isProtectedDataAvailable else { return }
        for vault in intake.waitingVaults {
            await TaskNotifications.service.withVault(vault) { session in
                guard await intake.drain(into: session).written > 0 else { return }
                await TaskNotifications.service.sendWritten(session)
            }
        }
    }
}

struct IntentTakeoverModifier: ViewModifier {
    let model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .task(id: LoadedSession(model.session)) { await IntentTakeover.run() }
            .onChange(of: scenePhase) {
                if scenePhase == .active {
                    Task { await IntentTakeover.run() }
                }
            }
            // A record may have waited until it was known which folders are protected.
            .onChange(of: model.session?.isProtectionUnclear) {
                if model.session?.isProtectionUnclear == false { Task { await IntentTakeover.run() } }
            }
            .onReceive(
                NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)
            ) { _ in
                Task { await IntentTakeover.run() }
            }
    }
}
