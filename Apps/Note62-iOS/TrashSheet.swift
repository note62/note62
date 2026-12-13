import SharedUI
import SwiftUI

// The trash of the vault on the phone and the tablet (docs/09, "Koš"): a plain list of what lies in `.trash/` with
// Restore, Delete Permanently and Empty Trash. The model is the one of the Mac (`TrashModel`); deleting for good
// always asks first.

struct TrashSheet: View {
    let model: TrashModel
    let onClose: () -> Void
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Trash")
                .font(.headline)
                .foregroundStyle(palette.text)
                .accessibilityAddTraits(.isHeader)
            Text("Items stay here for \(model.retentionDays) days, then they are deleted for good.")
                .font(.callout)
                .foregroundStyle(palette.muted)
            content
            HStack(spacing: 8) {
                ActionButton(title: "Empty Trash") { model.requestEmptyAll() }
                    .disabled(model.rows.isEmpty || model.isBusy)
                Spacer()
                ActionButton(title: "Done", kind: .primary, action: onClose)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.background)
        .presentationDetents([.medium, .large])
        .task { await model.load() }
        .confirmationDialog(
            question, isPresented: asking, titleVisibility: .visible, presenting: model.confirmation
        ) { asked in
            // `asked` is what the dialog was opened for: the dialog closes (and cancels) before this runs.
            Button("Delete Permanently", role: .destructive) { Task { await model.confirm(asked) } }
            Button("Cancel", role: .cancel) { model.cancel() }
        } message: { _ in
            Text("This cannot be undone.")
        }
        .alert(
            "The trash could not be changed",
            isPresented: Binding(get: { model.actionFailure != nil }, set: { if !$0 { model.dismissFailure() } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            if case .failed(let text)? = model.actionFailure { Text(text) }
        }
    }

    private var asking: Binding<Bool> {
        Binding(get: { model.confirmation != nil }, set: { if !$0 { model.cancel() } })
    }

    private var question: LocalizedStringKey {
        switch model.confirmation {
        case .delete(let row)?: "Delete “\(row.name)” permanently?"
        case .emptyAll(let rows)?: "Delete all \(rows.count) items permanently?"
        case nil: ""
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let failure):
            if case .unreadable(let text) = failure {
                VStack(spacing: 8) {
                    Label("The trash could not be read", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(palette.text)
                    Text(text).font(.callout).foregroundStyle(palette.muted)
                    ActionButton(title: "Try Again") { Task { await model.load() } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .loaded:
            if model.rows.isEmpty {
                Text("The trash is empty")
                    .foregroundStyle(palette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.rows) { row in
                    rowView(row)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
    }

    private func rowView(_ row: TrashRow) -> some View {
        HStack(spacing: 10) {
            Image(systemName: row.isLocked ? "lock" : "doc.text")
                .foregroundStyle(palette.muted)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.name).foregroundStyle(palette.text).lineLimit(1)
                Text(detail(row)).font(.footnote).foregroundStyle(palette.muted).lineLimit(1)
            }
        }
        .frame(minHeight: 44)
        .listRowBackground(Color.clear)
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if row.canRestore {
                Button {
                    Task { await model.restore(row) }
                } label: {
                    Label("Restore", systemImage: "arrow.uturn.backward")
                }
                .tint(palette.accent)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                model.requestDelete(row)
            } label: {
                Label("Delete Permanently", systemImage: "trash")
            }
        }
        .contextMenu {
            if row.canRestore {
                Button {
                    Task { await model.restore(row) }
                } label: {
                    Label("Restore", systemImage: "arrow.uturn.backward")
                }
            }
            Button(role: .destructive) {
                model.requestDelete(row)
            } label: {
                Label("Delete Permanently", systemImage: "trash")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            if row.canRestore {
                Button("Restore") { Task { await model.restore(row) } }
            }
            Button("Delete Permanently") { model.requestDelete(row) }
        }
        .disabled(model.isBusy)
    }

    private func detail(_ row: TrashRow) -> String {
        let days = String(localized: "Deleted for good in \(row.daysLeft) d")
        return row.folder.isEmpty ? days : "\(row.folder) · \(days)"
    }
}
