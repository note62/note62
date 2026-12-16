import SharedUI
import SwiftUI
import VaultKit

// The dialog of a move of several selected items into a folder (docs/09, "Soubory"). The model decides what moves
// and what fails; this only draws it.

struct BulkMoveSheet: View {
    let model: BulkMoveModel
    let session: VaultSession
    /// Closes the dialog; the items that could not be moved are passed on to be told to the user.
    let onClose: ([BulkFailure]) -> Void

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
        Picker("Into folder", selection: $model.destinationFolder) {
            Text(session.vault.name).tag("")
            ForEach(model.folders, id: \.self) { Text($0).tag($0) }
        }
        HStack {
            Spacer()
            Button("Cancel", role: .cancel) { onClose([]) }.keyboardShortcut(.cancelAction)
            Button("Move") { Task { await model.submit() } }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canSubmit)
        }
    }
}
