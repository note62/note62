import Foundation
import SharedUI

/// Gives the App Intents their vault. An intent that shows a note takes a window: every window registers its model, and
/// the intent uses the newest one that has a vault and waits a little for the vault to open when the intent started
/// the app. An intent that shows nothing runs without a window (``background``).
@MainActor
enum NoteIntentHost {
    private final class Entry {
        weak var model: AppModel?
        init(_ model: AppModel) { self.model = model }
    }

    private static var entries: [Entry] = []

    /// How long an intent waits for the vault (`attempts` looks, `pause` apart).
    private static let attempts = 100
    private static let pause = Duration.milliseconds(150)

    /// For the intents that show nothing. What they leave to be sent gets the time the system has for an app that left
    /// the screen; the background refresh sends what does not fit in.
    static let background = IntentVaults(service: TaskNotifications.service) { work in
        let time = AppBackgroundTime()
        Task {
            await work()
            time.end()
        }
    }

    /// The vault an intent means when it names none: the one of the window the user works in, else the one used last.
    static var currentVaultID: UUID? {
        NoteLinkOpener.shared.activeModel?.session?.vault.id ?? UserDefaultsVaultStore().lastVaultID
    }

    static func register(_ model: AppModel) {
        entries.removeAll { $0.model == nil }
        guard !entries.contains(where: { $0.model === model }) else { return }
        entries.append(Entry(model))
    }

    /// Shows the window of `session`, in which an intent opened a note: on the iPad another one may be in front.
    static func bringForward(_ session: VaultSession) {
        guard let model = entries.lazy.compactMap(\.model).first(where: { $0.session === session }) else { return }
        NoteLinkWindows.bringForward(model)
    }

    /// The session of an open vault that is ready for the intent (`needsIndex`: the index of the notes has settled).
    /// - Throws: ``NoteIntentFailure/noVault`` when there is none in time (``NoteIntentFailure/indexNotReady`` when
    ///   only the index is missing), and `CancellationError` when the intent is cancelled.
    static func session(needsIndex: Bool) async throws -> VaultSession {
        let found = try await NoteIntentWaiting.firstValue(
            attempts: attempts,
            poll: {
                entries.removeAll { $0.model == nil }
                return entries.reversed().lazy.compactMap { $0.model?.session }
                    .first { $0.isReadyForIntent(needsIndex: needsIndex) }
            },
            pause: { try await Task.sleep(for: pause) })
        if let found { return found }
        let loaded = entries.contains { $0.model?.session.map { $0.isReadyForIntent(needsIndex: false) } == true }
        throw loaded ? NoteIntentFailure.indexNotReady : NoteIntentFailure.noVault
    }

    /// The session of a window that shows the vault `vaultID`. When none does, the window the user works in opens it,
    /// like for a link to a note, also from the welcome screen.
    static func session(of vaultID: UUID) async throws -> VaultSession {
        // A window is there for links once it has restored its vault or has none.
        let window = try await NoteIntentWaiting.firstValue(
            attempts: attempts,
            poll: { NoteLinkOpener.shared.activeModel ?? NoteLinkOpener.shared.openModels.first },
            pause: { try await Task.sleep(for: pause) })
        guard let window else { throw NoteIntentFailure.noVault }
        if !entries.contains(where: { $0.model?.session?.vault.id == vaultID }) {
            guard await window.open(recentID: vaultID) else { throw NoteIntentFailure.noVault }
        }
        let found = try await NoteIntentWaiting.firstValue(
            attempts: attempts,
            poll: {
                let active = NoteLinkOpener.shared.activeModel?.session
                return ([active] + entries.reversed().map { $0.model?.session }).lazy.compactMap { $0 }
                    .first { $0.vault.id == vaultID && $0.isReadyForIntent(needsIndex: true) }
            },
            pause: { try await Task.sleep(for: pause) })
        guard let found else { throw NoteIntentFailure.indexNotReady }
        return found
    }
}
