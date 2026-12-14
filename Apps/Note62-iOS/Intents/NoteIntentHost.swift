import Foundation
import SharedUI

/// Gives the App Intents the vault the app has open. Every window registers its model; an intent uses the newest
/// one that has a vault, and waits a little for the vault to open when the intent started the app.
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

    static func register(_ model: AppModel) {
        entries.removeAll { $0.model == nil }
        guard !entries.contains(where: { $0.model === model }) else { return }
        entries.append(Entry(model))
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
}
