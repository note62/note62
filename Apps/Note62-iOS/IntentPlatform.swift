import SharedUI
import UIKit
import VaultKit

/// What the App Intents (`Apps/Note62-Intents`) need from the iPhone and the iPad.
@MainActor
enum IntentPlatform {
    private final class Entry {
        weak var model: AppModel?
        init(_ model: AppModel) { self.model = model }
    }

    private static var entries: [Entry] = []

    static func register(_ model: AppModel) {
        entries.removeAll { $0.model == nil }
        guard !entries.contains(where: { $0.model === model }) else { return }
        entries.append(Entry(model))
    }

    /// The windows, the newest first; also one that is still restoring its vault.
    static var models: [AppModel] { entries.reversed().compactMap(\.model) }

    /// The system opens the window of an app it brings to the front.
    static func prepareWindow() {}

    /// Shows the note an intent opened in `session`: on the phone the navigation has to leave the list for the editor,
    /// on the iPad another window may be in front.
    static func show(_ session: VaultSession) {
        SceneOpenedNotes.announce(session)
        if let model = models.first(where: { $0.session === session }) { NoteLinkWindows.bringForward(model) }
    }

    /// For the intents that show nothing. What they leave to be sent gets the time the system has for an app that left
    /// the screen; the background refresh sends what does not fit in.
    static let background = IntentVaults(service: TaskNotifications.service) { work in
        let time = AppBackgroundTime()
        Task {
            await work()
            time.end()
        }
    }

    /// Whether names may be said and the files of the vault can be read.
    static var isUnlocked: Bool { UIApplication.shared.isProtectedDataAvailable }

    /// Keeps what a locked device cannot write until it is unlocked.
    static func leave(_ kind: IntentRecord.Kind, _ text: String, vault: UUID) throws {
        try IntentTakeover.leave(kind, text, vault: vault)
    }

    /// The folders Shortcuts leave out besides the protected and hidden ones: those excluded from Spotlight.
    static func exclusions() -> SpotlightSettings { SpotlightSettingsStore.load() }
}
