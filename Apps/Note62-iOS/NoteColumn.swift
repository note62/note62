import EditorKit
import SharedUI
import SwiftUI
import VaultKit

/// Last column: the open note in the editor or in the preview.
struct NoteColumn: View {
    let session: VaultSession
    let host: PreviewHost
    @Binding var mode: ViewMode
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.themePalette) private var palette

    /// Side by side needs room (docs/09): the regular width of a tablet.
    private var modes: [ViewMode] { sizeClass == .regular ? ViewMode.allCases : [.editor, .preview] }

    var body: some View {
        content
            .background(palette.background)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if session.openNote != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Picker("View Mode", selection: $mode) {
                            ForEach(modes) { mode in
                                Label(mode.title, systemImage: mode.symbol).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelStyle(.iconOnly)
                        .frame(width: CGFloat(modes.count) * 52)
                    }
                }
            }
            // The preview keeps the text of the last note: it must not outlive the note.
            .onChange(of: session.openNote == nil, initial: true) { if session.openNote == nil { host.clear() } }
            // Going back to the list: nothing typed is lost.
            .onDisappear { session.openNote?.saveNow() }
    }

    private var title: String {
        guard let path = session.openNotePath else { return "" }
        return session.root.item(at: path)?.displayName ?? VaultPath.name(of: path)
    }

    @ViewBuilder private var content: some View {
        if let note = session.openNote {
            VStack(spacing: 0) {
                NoteWorkspace(
                    session: session, note: note, mode: effectiveMode, host: host, minimumSplitWidth: 640
                ) { theme in
                    EditorConfiguration(
                        theme: theme.theme, lineWidth: sizeClass == .regular ? 72 : nil, accent: theme.accent)
                }
                .id(note.path)
                SaveStatusFooter(status: note.status)
            }
        } else {
            switch session.note {
            case .none, .loaded:
                ContentUnavailableView(
                    "No note selected",
                    systemImage: "doc.text",
                    description: Text("Pick a note in the list."))
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .locked:
                ContentUnavailableView(
                    "This note is locked",
                    systemImage: "lock",
                    description: Text("Locked notes can be opened on the Mac for now."))
            case .failed(_, let failure):
                ContentUnavailableView(
                    "The note cannot be shown",
                    systemImage: "exclamationmark.triangle",
                    description: Text(NoteFailureText.message(failure)))
            }
        }
    }

    private var effectiveMode: ViewMode { modes.contains(mode) ? mode : .editor }
}

/// The footer of the note (docs/09): whether everything is written to the disk.
private struct SaveStatusFooter: View {
    let status: SaveStatus
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack {
            Spacer()
            switch status {
            case .saved:
                Text("Saved").foregroundStyle(palette.muted)
            case .unsaved, .saving:
                Text("Saving…").foregroundStyle(palette.muted)
            case .failed:
                Label("Not saved", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            }
        }
        .font(.caption)
        .padding(.horizontal, 16)
        .frame(height: 26)
        .overlay(alignment: .top) { Rectangle().fill(palette.border).frame(height: 1 / 3) }
        .background(palette.background)
    }
}
