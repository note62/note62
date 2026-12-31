import AgentKit
import AppKit
import GitKit
import SharedUI
import SwiftUI
import SyncKit
import ThemeKit

/// The button of the note bar that opens the history of the open note (docs/09): versions from Git and from the app,
/// and the comparison with the text of the note.
struct NoteHistoryButton: View {
    let session: VaultSession
    @Environment(\.gitState) private var git
    @State private var shown = false
    /// The version the question about restoring is shown for.
    @State private var restoring: Restore?
    @State private var failure: String?

    private struct Restore {
        let path: String
        let text: String
    }

    var body: some View {
        if let path = session.openNotePath, let note = session.openNote, !Self.isLocked(path) {
            Button {
                shown.toggle()
            } label: {
                HeaderIcon(symbol: .history)
            }
            .buttonStyle(.plain)
            .help("Note History")
            .accessibilityLabel(Text("Note History"))
            .popover(isPresented: $shown, arrowEdge: .bottom) {
                NoteHistoryView(
                    model: NoteHistoryModel(
                        path: path, currentText: note.text,
                        historyDirectory: VaultSupportFolders.history(
                            applicationSupport: FileManager.default.urls(
                                for: .applicationSupportDirectory, in: .userDomainMask)[0],
                            vaultID: session.vault.id),
                        repository: git?.repositoryReader.map(GitNoteHistoryRepository.init)),
                    onRestore: session.canRestoreNote(at: path)
                        ? { text in
                            shown = false
                            restoring = Restore(path: path, text: text)
                        } : nil
                )
                .solidPopover()
            }
            .alert(
                "Restore This Version?",
                isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }),
                presenting: restoring
            ) { restore in
                Button("Restore") { run(restore) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text(
                    """
                    The whole text of the note, including its properties, is replaced with this version. \
                    The present text stays in the history.
                    """
                )
            }
            .background {
                // A second alert needs a view of its own.
                Color.clear.alert(
                    "The version cannot be restored",
                    isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
                ) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(failure ?? "")
                }
            }
        }
    }

    private func run(_ restore: Restore) {
        Task {
            do {
                try await session.restoreNote(at: restore.path, to: restore.text)
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    /// A locked note keeps only sealed copies in the history and an encrypted file in Git: nothing to compare.
    private static func isLocked(_ path: String) -> Bool { path.hasSuffix(".n62lock") }
}

private struct NoteHistoryView: View {
    @State var model: NoteHistoryModel
    /// Asks to restore the text of a version; `nil` when the note cannot be written.
    let onRestore: ((String) -> Void)?
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 0) {
            header
            ThinDivider(palette: chrome)
            if model.isLoading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.sources.isEmpty {
                VStack(spacing: 6) {
                    Text("There are no earlier versions of this note.")
                    Text("A version is kept when you save the note in the editor (at most once in 10 minutes).")
                }
                .foregroundStyle(chrome.muted)
                .multilineTextAlignment(.center)
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    list.frame(minWidth: 200, idealWidth: 220, maxWidth: 280)
                    comparison.frame(minWidth: 280)
                }
            }
        }
        .frame(width: 660, height: 420)
        .task { await model.load() }
    }

    private var header: some View {
        HStack {
            Text("Note History").fontWeight(.semibold)
            Spacer()
            if model.sources.count > 1 {
                AppSegmentedControl(
                    options: model.sources.map { ($0, Text(Self.name(of: $0))) },
                    selection: Binding(get: { model.source ?? model.sources[0] }, set: { model.source = $0 }))
            }
        }
        .padding(10)
    }

    private static func name(of source: NoteHistorySource) -> LocalizedStringKey {
        switch source {
        case .app: "Saved Versions"
        case .git: "Git"
        }
    }

    private var list: some View {
        List(selection: $model.selection) {
            ForEach(model.shownEntries) { entry in
                HistoryEntryRow(title: entry.title, detail: entry.detail).tag(entry.id)
            }
        }
        .listStyle(.plain)
        // The list lies on the background of the popover, not on the one of the system list (#1000).
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder private var comparisonContent: some View {
        switch model.comparison {
        case .none:
            message("Select a version to compare it with the note.")
        case .loading:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .same: message("The note is the same as this version.")
        case .notText: message("This version is not a text.")
        case .tooLarge: message("This version is too large to compare.")
        case .missing: message("This version could not be read.")
        case .rows(let rows):
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in DiffRowView(row: row) }
                }
            }
        }
    }

    /// The comparison and, whenever the text of the version is known (also when it equals the note), the buttons that
    /// copy it and restore it.
    private var comparison: some View {
        VStack(spacing: 0) {
            comparisonContent
            if let text = model.versionText {
                ThinDivider(palette: chrome)
                HStack {
                    Spacer()
                    Button("Copy Version Text") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    if let onRestore {
                        Button("Restore This Version") { onRestore(text) }
                            .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                            .disabled(!model.changesNote)
                    }
                }
                .padding(8)
            }
        }
    }

    private func message(_ text: LocalizedStringKey) -> some View {
        Text(text).foregroundStyle(chrome.muted).multilineTextAlignment(.center).padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A version in the list: the texts of the palette, and on the selection of the list (drawn in the accent) the color
/// made for the accent, not the dark texts of a light page on it (#1000).
private struct HistoryEntryRow: View {
    let title: String
    let detail: String
    @Environment(\.chrome) private var chrome
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let selected = prominence == .increased
        VStack(alignment: .leading, spacing: 2) {
            Text(title).lineLimit(2)
                .foregroundStyle(selected ? chrome.onAccentFill : chrome.text)
            Text(detail).font(.caption).lineLimit(1)
                .foregroundStyle(selected ? chrome.onAccentFill.opacity(0.85) : chrome.muted)
        }
    }
}

private struct DiffRowView: View {
    let row: HistoryDiffRow
    @Environment(\.chrome) private var chrome

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(chrome.muted)
            .padding(.horizontal, 10).padding(.vertical, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(chrome.text.opacity(0.04))
    }

    var body: some View {
        switch row.content {
        case .skipped(let count):
            Text("\(count) unchanged lines")
                .font(.caption)
                .foregroundStyle(chrome.muted)
                .padding(.horizontal, 10).padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(chrome.text.opacity(0.04))
        case .versionLacksFinalBreak:
            note("The version has no line break at the end.")
        case .noteLacksFinalBreak:
            note("The note has no line break at the end.")
        case .line(let kind, let text):
            Text((kind == .added ? "+ " : kind == .removed ? "− " : "  ") + (text.isEmpty ? " " : text))
                .font(.system(size: 12, design: .monospaced))
                .padding(.horizontal, 10).padding(.vertical, 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    kind == .added
                        ? chrome.stateColors.success.opacity(0.18)
                        : kind == .removed ? chrome.stateColors.danger.opacity(0.18) : .clear)
        }
    }
}
