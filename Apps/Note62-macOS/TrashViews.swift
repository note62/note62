import SharedUI
import SwiftUI
import ThemeKit

// The trash of the vault (docs/09, "Koš"): a sheet with what lies in `.trash/`, with Restore, Delete Permanently and
// Empty Trash. The model is the one of the iPhone (`TrashModel`); deleting for good always asks first.

extension View {
    /// The sheet of the trash of `session`, opened by Soubor › Koš… (`showTrash`).
    func trashBrowser(of session: VaultSession) -> some View {
        modifier(TrashBrowser(session: session))
    }
}

private struct TrashBrowser: ViewModifier {
    let session: VaultSession
    @State private var isShown = false

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isShown) {
                TrashHost(session: session) { isShown = false }
            }
            .focusedSceneValue(\.showTrash, $isShown)
            .environment(\.openTrash) { isShown = true }
    }
}

extension EnvironmentValues {
    /// Opens the trash of the window (the row at the bottom of the tree of files).
    @Entry var openTrash: (() -> Void)?
}

/// The trash at the very bottom of the tree of files (docs/09): it stays in place while the tree scrolls and opens
/// the sheet of the trash.
struct SidebarTrashRow: View {
    @Environment(\.chrome) private var chrome
    @Environment(\.openTrash) private var openTrash
    @State private var hovering = false

    var body: some View {
        if let openTrash {
            VStack(spacing: 0) {
                chrome.hairline.frame(height: 1)
                Button(action: openTrash) {
                    HStack(spacing: 4) {
                        Color.clear.frame(width: 14, height: 20)
                        Image(systemName: "trash")
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(chrome.muted)
                            .frame(width: 15)
                        Text("Trash").lineLimit(1)
                    }
                    .chromeFont(12.5)
                    .foregroundStyle(chrome.text)
                    .padding(.leading, 2)
                    .padding(.trailing, 6)
                    .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? chrome.hover : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .help("Show what was moved to the trash")
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
            }
        }
    }
}

/// Makes the model when the sheet opens, so that every opening reads the trash again.
private struct TrashHost: View {
    @State private var model: TrashModel
    let onClose: () -> Void

    init(session: VaultSession, onClose: @escaping () -> Void) {
        _model = State(initialValue: session.makeTrashModel())
        self.onClose = onClose
    }

    var body: some View {
        TrashSheet(model: model, onClose: onClose)
    }
}

struct TrashSheet: View {
    let model: TrashModel
    let onClose: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Trash").font(.headline).accessibilityAddTraits(.isHeader)
            Text("Items stay here for \(model.retentionDays) days, then they are deleted for good.")
                .font(.callout)
                .foregroundStyle(.secondary)
            content
            HStack {
                Button("Empty Trash") { model.requestEmptyAll() }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .disabled(model.rows.isEmpty || model.isBusy)
                Spacer()
                Button("Done", action: onClose)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(AppButtonStyle(.primary, palette: chrome))
            }
        }
        .padding(20)
        .frame(width: 520, height: 420)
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
                    Text(text).font(.callout).foregroundStyle(.secondary)
                    Button("Try Again") { Task { await model.load() } }
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .loaded:
            if model.rows.isEmpty {
                Text("The trash is empty")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.rows) { row in
                    TrashRowView(row: row, model: model)
                }
                .listStyle(.plain)
            }
        }
    }
}

private struct TrashRowView: View {
    let row: TrashRow
    let model: TrashModel
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: row.isLocked ? "lock" : "doc.text")
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.name).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if row.canRestore {
                Button("Restore") { Task { await model.restore(row) } }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .accessibilityLabel(Text("Restore “\(row.name)”"))
            }
            Button("Delete Permanently") { model.requestDelete(row) }
                .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                .accessibilityLabel(Text("Delete “\(row.name)” permanently"))
        }
        .disabled(model.isBusy)
        .accessibilityElement(children: .contain)
    }

    private var detail: String {
        let days = String(localized: "Deleted for good in \(row.daysLeft) d")
        return row.folder.isEmpty ? days : "\(row.folder) · \(days)"
    }
}
