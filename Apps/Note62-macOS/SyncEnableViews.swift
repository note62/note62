import SharedUI
import SwiftUI
import SyncKit
import ThemeKit

/// The state of a running synchronization at the top of Settings › Synchronization (docs/09): the headline, the last
/// run or the failure.
struct SyncStatusSection: View {
    let service: SyncService

    var body: some View {
        Section {
            LabeledContent("Status") { Text(service.indicator.headline) }
            if let failure = service.failure { SyncFailureText(failure: failure) }
            if let last = service.lastRun {
                LabeledContent("Last Sync") { Text(last, format: .relative(presentation: .named)) }
            } else if service.failure == nil {
                Text("The first synchronization is running.").foregroundStyle(.secondary)
            }
        }
    }
}

/// The button that starts, pauses or resumes the synchronization of the vault, with "Apply Changes" for a changed
/// form while it runs. Which button and when it is active is `SyncEnableControls` (SharedUI).
struct SyncEnableSection: View {
    let model: SyncSettingsModel
    let service: SyncService
    @Environment(\.chrome) private var chrome

    var body: some View {
        let controls = SyncEnableControls(model: model)
        Section {
            HStack {
                Button(title(for: controls.action)) { Task { await controls.perform(on: model) } }
                    .buttonStyle(AppButtonStyle(controls.action == .pause ? .secondary : .primary, palette: chrome))
                    .disabled(!controls.isActionEnabled)
                if controls.showsApply {
                    Button("Apply Changes") { Task { await model.apply() } }
                        .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                }
            }
            if let error = model.setupError { SetupErrorText(error: error) }
        } footer: {
            if controls.showsFirstRunNote {
                Text(
                    "Starting tests the connection first. The first run uploads the vault and downloads what is on the server."
                )
            }
        }
    }

    private func title(for action: SyncEnableControls.Action) -> LocalizedStringKey {
        switch action {
        case .start: "Start Synchronizing"
        case .pause: "Pause"
        case .resume: "Resume Synchronizing"
        }
    }
}
