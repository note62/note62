import EditorKit
import PreviewKit
import SharedUI
import SwiftUI
import ThemeKit
import UIKit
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
                NoteWorkspace(session: session, note: note, mode: effectiveMode, host: host)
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
                    description: Text(Self.message(failure)))
            }
        }
    }

    private var effectiveMode: ViewMode { modes.contains(mode) ? mode : .editor }

    private static func message(_ failure: NoteFailure) -> String {
        switch failure {
        case .notFound: String(localized: "The note no longer exists.")
        case .notUTF8: String(localized: "The file is not valid UTF-8 text.")
        case .symbolicLink: String(localized: "The note is a symbolic link, which Note62 does not follow.")
        case .tooLarge: String(localized: "The file is too large to be shown as a note.")
        case .other(let message): message
        }
    }
}

/// The editor and the preview of one note. The editor stays in the view in every mode (its undo history and unsaved
/// text live in it); in the preview mode it is only hidden.
private struct NoteWorkspace: View {
    let session: VaultSession
    let note: OpenNote
    let mode: ViewMode
    let host: PreviewHost
    @Environment(\.activeTheme) private var theme
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        GeometryReader { geometry in
            // Side by side only when both halves are wide enough to read.
            let split = mode == .split && geometry.size.width >= 640
            let half = geometry.size.width / 2
            ZStack(alignment: .leading) {
                EditorView(
                    session: note.editor,
                    configuration: EditorConfiguration(
                        theme: theme.theme, lineWidth: sizeClass == .regular ? 72 : nil, accent: theme.accent)
                )
                .frame(width: split ? half : geometry.size.width)
                .opacity(mode == .preview ? 0 : 1)
                .allowsHitTesting(mode != .preview)
                .accessibilityHidden(mode == .preview)
                if mode != .editor {
                    HStack(spacing: 0) {
                        if split { Divider() }
                        PreviewView(controller: host.controller)
                    }
                    .frame(width: split ? half : geometry.size.width)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .onAppear { refreshPreview() }
        .onChange(of: mode) {
            // The keyboard belongs to the editor.
            if mode == .preview {
                UIApplication.shared.sendAction(
                    #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
            refreshPreview()
        }
        .onChange(of: note.text) { if mode != .editor { host.show(text: note.text, path: note.path) } }
        .onChange(of: session.root) { if mode != .editor { host.updateLinks(root: session.root, note: note.path) } }
        .onChange(of: theme) { if mode != .editor { host.applyTheme(theme) } }
        .alert(
            "The note changed on disk",
            isPresented: Binding(get: { note.conflict != nil }, set: { _ in })
        ) {
            Button("Keep My Version", role: .cancel) { note.resolveConflict(.keepLocal) }
            Button("Load from Disk", role: .destructive) { note.resolveConflict(.useDisk) }
        } message: {
            Text("The file was changed by another app while you had unsaved changes here.")
        }
    }

    private func refreshPreview() {
        guard mode != .editor else { return }
        host.attach(session)
        host.applyTheme(theme)
        host.updateLinks(root: session.root, note: note.path)
        host.show(text: note.text, path: note.path)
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
