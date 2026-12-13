import SharedUI
import SwiftUI
import ThemeKit

/// The question when a saved conversation of the agent cannot be encrypted: delete it and protect the notes, or leave
/// everything as it is (docs/16). Shown instead of the buttons of the lock dialog.
struct HistoryLossPrompt: View {
    let model: LockFlowModel
    @Environment(\.themePalette) private var palette

    var body: some View {
        if model.historyLoss != nil {
            Text(model.historyLossMessage)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Button("Delete Conversations and Protect", role: .destructive) {
                model.answerHistoryLoss(.deleteAndProtect)
            }
            .buttonStyle(TouchButtonStyle(base: AppButtonStyle(.primary, palette: palette)))
            Button("Do Not Protect", role: .cancel) { model.answerHistoryLoss(.cancel) }
                .buttonStyle(TouchButtonStyle(base: AppButtonStyle(.secondary, palette: palette)))
        }
    }
}
