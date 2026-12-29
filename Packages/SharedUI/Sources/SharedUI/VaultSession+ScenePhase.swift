import SwiftUI

extension VaultSession {
    /// The app changed its scene phase (iOS, docs/16). Going to the background locks at once, with no delay: the open
    /// locked note is saved first and the key leaves the memory. `.inactive` (the control center, an incoming call,
    /// the app switcher) never locks; the cover of the app is ``PrivacyCover`` and the idle timeout does the rest.
    /// Returns `false` only when the locking was refused because the open note could not be saved.
    @discardableResult
    public func scenePhaseDidChange(to phase: ScenePhase) -> Bool {
        // The system may end the app from now on without another word.
        if phase != .active { keepEntryDrafts() }
        switch phase {
        // A window of the iPad may go while another one still shows a journal.
        case .background: return lockNotesOfClosingWindow()
        case .active:
            locks.tick()
            return true
        default: return true
        }
    }
}
