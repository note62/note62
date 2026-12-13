import EditorKit
import PreviewKit
import SwiftUI
import ThemeKit
import VaultKit

#if canImport(UIKit)
import UIKit
#endif

/// The editor and the preview of one note, shared by the Mac and the iOS app. The editor stays in the view in every
/// mode (its undo history and unsaved text live in it); in the preview mode it is only hidden.
public struct NoteWorkspace: View {
    let session: VaultSession
    let note: OpenNote
    let mode: ViewMode
    let host: PreviewHost
    let configuration: (ActiveTheme) -> EditorConfiguration
    let minimumSplitWidth: CGFloat

    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var theme: ActiveTheme { appearance.active(colorScheme, contrast) }

    /// - Parameters:
    ///   - configuration: the editor settings for the theme (fonts, margins, line width differ per platform).
    ///   - minimumSplitWidth: below this width the mode "side by side" shows the editor only, because two halves
    ///     that narrow cannot be read (and a preview over the editor would take its touches).
    public init(
        session: VaultSession, note: OpenNote, mode: ViewMode, host: PreviewHost, minimumSplitWidth: CGFloat = 0,
        configuration: @escaping (ActiveTheme) -> EditorConfiguration
    ) {
        self.session = session
        self.note = note
        self.mode = mode
        self.host = host
        self.minimumSplitWidth = minimumSplitWidth
        self.configuration = configuration
    }

    public var body: some View {
        GeometryReader { geometry in
            let shown = Self.layout(mode, width: geometry.size.width, minimumSplitWidth: minimumSplitWidth)
            let split = shown == .split
            let half = geometry.size.width / 2
            ZStack(alignment: .leading) {
                editorView(obscured: shown == .preview)
                    .frame(width: split ? half : geometry.size.width)
                    .opacity(shown == .preview ? 0 : 1)
                    .allowsHitTesting(shown != .preview)
                    .accessibilityHidden(shown == .preview)
                if shown != .editor {
                    HStack(spacing: 0) {
                        if split { Divider() }
                        PreviewView(controller: host.controller)
                    }
                    .frame(width: split ? half : geometry.size.width)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .onChange(of: split, initial: true) {
                host.editorScrollListenerDidChange = { [self] in installEditorScroll(sync: split) }
                setScrollSync(split)
            }
        }
        .onDisappear { stopScrollSync() }
        .onAppear { refreshPreview() }
        .onChange(of: mode) {
            #if canImport(UIKit)
            // The keyboard belongs to the editor.
            if mode == .preview {
                UIApplication.shared.sendAction(
                    #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
            #endif
            refreshPreview()
        }
        .onChange(of: note.previewSource) {
            if mode != .editor { host.show(text: note.previewSource, path: note.path) }
        }
        .onChange(of: session.root) { if mode != .editor { host.updateLinks(root: session.root, note: note.path) } }
        .onChange(of: theme) { if mode != .editor { host.applyTheme(theme) } }
        .onChange(of: session.indexRevision) { if mode != .editor { host.refreshTaskViews() } }
        // a file that a diagram includes from a locked folder is readable only while the notes are unlocked
        .onChange(of: session.locks.state) { if mode != .editor { host.refreshTaskViews() } }
        .onChange(of: session.diagramRevision) { if mode != .editor { host.refreshDiagramEmbeds() } }
        .onChange(of: session.savedViewsRevision) { if mode != .editor { host.refreshTaskViews() } }
        .onChange(of: session.dayRevision) { if mode != .editor { host.refreshClock() } }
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

    /// The editor. Alone under the preview it is hidden for AppKit too: a view that is only transparent keeps its
    /// cursor rects, and its I-beam would flash over the hand of a task circle in the preview above it.
    private func editorView(obscured: Bool) -> EditorView {
        var view = EditorView(session: note.editor, configuration: configuration(theme))
        #if os(macOS)
        view.isObscured = obscured
        #endif
        return view
    }

    /// What is on screen: "side by side" needs `minimumSplitWidth`, otherwise only the editor is shown.
    static func layout(_ mode: ViewMode, width: CGFloat, minimumSplitWidth: CGFloat) -> ViewMode {
        mode == .split && width < minimumSplitWidth ? .editor : mode
    }

    /// Side by side the editor and the preview scroll together, whichever the user moves (by source lines, so the
    /// same text is next to each other); the editor does not report the scroll it was told to make, and the
    /// preview does not either, so the two do not chase each other.
    private func setScrollSync(_ on: Bool) {
        let editor = note.editor
        installEditorScroll(sync: on)
        guard on else {
            host.onScrollLine = nil
            return
        }
        host.onScrollLine = { line in editor.scroll(toTopLine: line) }
        // The preview starts where the editor is: it is scrolled with its next render, before it is shown.
        host.controller.scrollWithNextRender(toLine: editor.topLine())
    }

    /// The editor reports its scroll (it works out the top line each time, so only when it is needed): side by side
    /// the preview follows it, and the outline listens through `PreviewHost.onEditorScroll`. The preview is made
    /// only side by side: in the editor alone nothing here may touch `host.controller` (it creates the web view).
    private func installEditorScroll(sync: Bool) {
        guard sync || host.onEditorScroll != nil else {
            note.editor.onScroll = nil
            return
        }
        let controller = sync ? host.controller : nil
        note.editor.onScroll = { [weak host] line in
            controller?.scroll(toLine: line)
            host?.onEditorScroll?(line)
        }
    }

    private func stopScrollSync() {
        host.editorScrollListenerDidChange = nil
        note.editor.onScroll = nil
        host.onScrollLine = nil
    }

    private func refreshPreview() {
        guard mode != .editor else { return }
        host.attach(session)
        host.applyTheme(theme)
        host.updateLinks(root: session.root, note: note.path)
        host.show(text: note.previewSource, path: note.path)
    }
}
