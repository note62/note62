import EditorKit
import PreviewKit
import SharedUI
import SwiftUI
import ThemeKit

/// Middle column: the open note in the editor, the preview or both.
struct NoteDetailView: View {
    let session: VaultSession
    let mode: ViewMode
    let host: PreviewHost

    var body: some View {
        VStack(spacing: 0) {
            if !session.tabs.isEmpty { TabBarView(session: session) }
            content
        }
        // The preview keeps the text of the last note: it must not outlive the editor of a locked note (⌘L, a
        // closed tab, an attachment shown instead of the note).
        .onChange(of: previewIsHidden, initial: true) { if previewIsHidden { host.clear() } }
    }

    private var previewIsHidden: Bool {
        session.openView != nil || session.openAttachmentPath != nil || session.openNote == nil
    }

    @ViewBuilder private var content: some View {
        if let view = session.openView {
            ViewPanel(session: session, model: view)
                .id(view.id)
        } else if let attachment = session.openAttachmentPath {
            AttachmentView(session: session, path: attachment)
        } else if let note = session.openNote {
            NoteWorkspace(session: session, note: note, mode: mode, host: host)
                .id(note.path)
        } else {
            switch session.note {
            case .none, .loaded:
                ContentUnavailableView(
                    "No note selected",
                    systemImage: "doc.text",
                    description: Text("Pick a note in the sidebar."))
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .locked(let path):
                // The preview of the note that was open must not keep its text.
                LockedNoteView(session: session, path: path)
                    .id(path)
                    .onAppear { host.clear() }
            case .failed(_, let failure):
                ContentUnavailableView(
                    "The note cannot be shown",
                    systemImage: "exclamationmark.triangle",
                    description: Text(Self.message(failure)))
            }
        }
    }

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

/// The editor and the preview of one note. The editor stays in the window in every mode (its undo history and
/// unsaved text live in it); in the preview mode it is only hidden.
struct NoteWorkspace: View {
    let session: VaultSession
    let note: OpenNote
    let mode: ViewMode
    let host: PreviewHost

    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var theme: ActiveTheme { appearance.active(colorScheme, contrast) }

    var body: some View {
        GeometryReader { geometry in
            let half = geometry.size.width / 2
            ZStack(alignment: .leading) {
                EditorView(
                    session: note.editor, configuration: EditorConfiguration(theme: theme.theme, accent: theme.accent)
                )
                .frame(width: mode == .split ? half : geometry.size.width)
                .opacity(mode == .preview ? 0 : 1)
                .allowsHitTesting(mode != .preview)
                .accessibilityHidden(mode == .preview)
                if mode != .editor {
                    HStack(spacing: 0) {
                        if mode == .split { Divider() }
                        PreviewView(controller: host.controller)
                    }
                    .frame(width: mode == .split ? half : geometry.size.width)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .onAppear { refreshPreview() }
        .onChange(of: mode) { refreshPreview() }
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

/// Saving state in the toolbar (nothing while everything is saved).
struct SaveStatusView: View {
    let status: SaveStatus?

    var body: some View {
        switch status {
        case .unsaved, .saving:
            Label("Saving…", systemImage: "circle.fill")
                .labelStyle(.titleAndIcon)
                .font(.caption)
                .foregroundStyle(.secondary)
        case .failed(let message):
            Label("Not saved", systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .help(message)
        case .saved, .none:
            EmptyView()
        }
    }
}
