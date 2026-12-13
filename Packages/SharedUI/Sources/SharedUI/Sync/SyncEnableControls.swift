import Foundation

/// What the "run" part of Settings › Synchronization offers (docs/09): which button starts, pauses or resumes the
/// synchronization of the vault and when it can be pressed. Pure decision, so the Mac and iOS views only show it.
public struct SyncEnableControls: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        /// Not running and nothing usable stored yet: tests the connection and starts the first run.
        case start
        /// Running: stops the runs, the settings and the credentials stay.
        case pause
        /// Paused with the settings stored: starts again with them.
        case resume
    }

    public let action: Action
    /// Whether the button can be pressed (a pause always can; starting needs a form that can be tested).
    public let isActionEnabled: Bool
    /// "Apply Changes": the form changed while the synchronization runs.
    public let showsApply: Bool
    /// The status (last run, in progress, failure) belongs on top of the section.
    public let showsStatus: Bool
    /// The explanation of the first run (upload of the vault, download of what the server holds) under the button.
    public let showsFirstRunNote: Bool

    /// - Parameters:
    ///   - isRunning: the synchronization of the vault is on.
    ///   - canTest: the form has what the connection test needs.
    ///   - hasChanges: the form differs from the stored account.
    ///   - hasSavedSetup: a tested connection and its credentials are stored (the vault was synchronized before).
    public init(isRunning: Bool, canTest: Bool, hasChanges: Bool, hasSavedSetup: Bool) {
        if isRunning {
            action = .pause
            isActionEnabled = true
            showsApply = hasChanges
            showsStatus = true
            showsFirstRunNote = false
        } else if hasSavedSetup && !hasChanges {
            action = .resume
            isActionEnabled = canTest
            showsApply = false
            showsStatus = false
            showsFirstRunNote = false
        } else {
            action = .start
            isActionEnabled = canTest
            showsApply = false
            showsStatus = false
            showsFirstRunNote = true
        }
    }

    @MainActor public init(model: SyncSettingsModel) {
        self.init(
            isRunning: model.service.isEnabled, canTest: model.canTest, hasChanges: model.hasChanges,
            hasSavedSetup: model.service.account.isTested && model.hasStoredSecret)
    }

    /// Does what the button says: start and resume test and save the form first, a pause only switches off.
    @MainActor public func perform(on model: SyncSettingsModel) async {
        await model.setEnabled(action != .pause)
    }
}
