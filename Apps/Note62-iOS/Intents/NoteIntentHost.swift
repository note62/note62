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

    static func register(_ model: AppModel) {
        entries.removeAll { $0.model == nil }
        guard !entries.contains(where: { $0.model === model }) else { return }
        entries.append(Entry(model))
    }

    /// The session of an open vault that has finished loading.
    /// - Throws: ``NoteIntentFailure/noVault`` when there is none after `timeout`.
    static func session(timeout: Duration = .seconds(15)) async throws -> VaultSession {
        let deadline = ContinuousClock.now + timeout
        while true {
            entries.removeAll { $0.model == nil }
            if let session = entries.reversed().lazy.compactMap({ $0.model?.session }).first(where: { !$0.isLoading }) {
                return session
            }
            guard ContinuousClock.now < deadline else { throw NoteIntentFailure.noVault }
            try? await Task.sleep(for: .milliseconds(150))
        }
    }
}
