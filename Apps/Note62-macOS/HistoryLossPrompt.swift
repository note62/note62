import SharedUI
import SwiftUI
import ThemeKit

/// The question when a saved conversation of the agent cannot be encrypted: delete it and protect the notes, or leave
/// everything as it is (docs/16). Shown instead of the buttons of the lock dialog.
struct HistoryLossPrompt: View {
    let model: LockFlowModel
    @Environment(\.chrome) private var chrome

    var body: some View {
        if model.historyLoss != nil {
            Text(model.historyLossMessage)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Do Not Protect", role: .cancel) { model.answerHistoryLoss(.cancel) }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                Button("Delete Conversations and Protect", role: .destructive) {
                    model.answerHistoryLoss(.deleteAndProtect)
                }
                .buttonStyle(AppButtonStyle(.primary, palette: chrome))
            }
        }
    }
}
