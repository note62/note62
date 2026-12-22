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
    @Environment(NoteColumnMetrics.self) private var metrics: NoteColumnMetrics?
    @State private var linkFailure: String?

    /// Side by side needs room (docs/09): the regular width of a window and a column wide enough for two halves.
    private var modes: [ViewMode] {
        NoteLayoutPolicy.availableModes(isRegularWidth: sizeClass == .regular, columnWidth: metrics?.width)
    }

    var body: some View {
        content
            .background(palette.background)
            .onGeometryChange(
                for: CGFloat.self,
                of: { $0.size.width },
                action: { width in
                    if metrics?.width != width { metrics?.width = width }
                }
            )
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if session.openNote != nil {
                    ToolbarItem(placement: .topBarTrailing) { AgentToolbarButton() }
                    ToolbarItem(placement: .topBarTrailing) {
                        Picker("View Mode", selection: Binding(get: { effectiveMode }, set: { mode = $0 })) {
                            ForEach(modes) { mode in
                                Label(mode.title, icon: mode.symbol).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelStyle(.iconOnly)
                        .frame(width: CGFloat(modes.count) * 52)
                    }
                    if let path = session.openNotePath, session.canCopyLink(path) {
                        ToolbarItem(placement: .topBarTrailing) { noteMenu(path) }
                    }
                }
            }
            // The preview keeps the text of the last note: it must not outlive the note.
            .onChange(of: session.openNote == nil, initial: true) { if session.openNote == nil { host.clear() } }
            // Going back to the list: nothing typed is lost.
            .onDisappear { session.openNote?.saveNow() }
            .alert(
                "The change could not be made",
                isPresented: Binding(get: { linkFailure != nil }, set: { if !$0 { linkFailure = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(linkFailure ?? "")
            }
    }

    /// The actions of the open note.
    private func noteMenu(_ path: String) -> some View {
        Menu {
            Button {
                Task { linkFailure = await copyNoteLink(path, in: session) }
            } label: {
                Label("Copy Link", icon: .link)
            }
        } label: {
            Label("Note Actions", icon: .more).labelStyle(.iconOnly)
        }
    }

    private var title: String {
        guard let path = session.openNotePath else { return "" }
        return session.root.item(at: path)?.displayName ?? VaultPath.name(of: path)
    }

    @ViewBuilder private var content: some View {
        if let note = session.openNote {
            VStack(spacing: 0) {
                NoteWorkspace(
                    session: session, note: note, mode: effectiveMode, host: host,
                    minimumSplitWidth: NoteLayoutPolicy.minimumSplitWidth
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
                    icon: .note,
                    description: Text("Pick a note in the list."))
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .locked(let path):
                LockedNoteScreen(session: session, path: path)
            case .failed(_, let failure):
                ContentUnavailableView(
                    "The note cannot be shown",
                    icon: .alert,
                    description: Text(NoteFailureText.message(failure)))
            }
        }
    }

    private var effectiveMode: ViewMode {
        NoteLayoutPolicy.shown(mode, isRegularWidth: sizeClass == .regular, columnWidth: metrics?.width)
    }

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
                Label("Not saved", icon: .alert).foregroundStyle(.red)
            }
        }
        .font(.caption)
        .padding(.horizontal, 16)
        .frame(height: 26)
        .overlay(alignment: .top) { Rectangle().fill(palette.border).frame(height: 1 / 3) }
        .background(palette.background)
    }
}

/// The width of the note column, measured by the column and read by the window: it decides whether "side by side"
/// is offered and whether its shortcut works (`NoteLayoutPolicy`).
@MainActor
@Observable
final class NoteColumnMetrics {
    var width: CGFloat?
}
