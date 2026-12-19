import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

// The dialog of a move of several selected items into a folder (docs/09, "Soubory"). The model decides what moves
// and what fails; this only draws it.

struct BulkMoveSheet: View {
    let model: BulkMoveModel
    let session: VaultSession
    /// Closes the dialog; the items that could not be moved are passed on to be told to the user.
    let onClose: ([BulkFailure]) -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(BulkText.moveTitle(model.paths.count)).font(.headline)
            switch model.phase {
            case .input: input
            case .applying:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Changing links…")
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 12)
            case .done: EmptyView()
            }
        }
        .padding(20)
        .frame(width: 460)
        .onChange(of: model.phase) {
            if case .done(let outcome) = model.phase { onClose(outcome.failures) }
        }
    }

    @ViewBuilder private var input: some View {
        @Bindable var model = model
        LabeledContent("Into folder") {
            AppPopup(
                options: [("", Text(verbatim: session.vault.name))] + model.folders.map { ($0, Text(verbatim: $0)) },
                selection: $model.destinationFolder)
        }
        HStack {
            Spacer()
            Button("Cancel", role: .cancel) { onClose([]) }.keyboardShortcut(.cancelAction)
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            Button("Move") { Task { await model.submit() } }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(AppButtonStyle(.primary, palette: chrome))
                .disabled(!model.canSubmit)
        }
    }
}
