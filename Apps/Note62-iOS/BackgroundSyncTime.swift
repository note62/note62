import SharedUI
import UIKit

/// The background time of the system for ``BackgroundSync``: the synchronization that is finished when the app
/// leaves the foreground (docs/06).
@MainActor
struct SystemBackgroundTime: BackgroundTime {
    /// One for the app: it knows the phases of all windows.
    static let sync = BackgroundSync(time: SystemBackgroundTime())

    func begin(expired: @escaping @MainActor () -> Void) -> Int? {
        let task = UIApplication.shared.beginBackgroundTask(withName: "com.note62.app.finish-sync") {
            MainActor.assumeIsolated { expired() }
        }
        return task == .invalid ? nil : task.rawValue
    }

    func end(_ task: Int) {
        UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: task))
    }
}
