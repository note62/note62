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
    /// The preview of an HTML file with the switch "Source / Render" (#832): gets the source preview and wraps it. The
    /// app that has no such switch leaves it out, and the file is shown as its source.
    let htmlPreview: ((OpenNote, PreviewView) -> AnyView)?

    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    /// The theme of the surface: the editor and the preview can be light in a dark window and the other way round
    /// (docs/09, "Plocha poznámky").
    private var theme: ActiveTheme { appearance.surface(colorScheme, contrast) }

    /// - Parameters:
    ///   - configuration: the editor settings for the theme (fonts, margins, line width differ per platform).
    ///   - minimumSplitWidth: below this width the mode "side by side" shows the editor only, because two halves
    ///     that narrow cannot be read (and a preview over the editor would take its touches).
    public init(
        session: VaultSession, note: OpenNote, mode: ViewMode, host: PreviewHost, minimumSplitWidth: CGFloat = 0,
        configuration: @escaping (ActiveTheme) -> EditorConfiguration,
        htmlPreview: ((OpenNote, PreviewView) -> AnyView)? = nil
    ) {
        self.session = session
        self.note = note
        self.mode = mode
        self.host = host
        self.minimumSplitWidth = minimumSplitWidth
        self.htmlPreview = htmlPreview
        self.configuration = configuration
    }

    /// The entry of a journal that is read (opened from its timeline); `nil` for every other note and mode.
    private var reading: JournalEntryReading? {
        guard mode == .preview, session.entryMode != nil else { return nil }
        return JournalEntryReading(path: note.path, text: note.previewSource)
    }

    private var previewText: String { reading?.text ?? note.previewSource }

    public var body: some View {
        GeometryReader { geometry in
            let shown = Self.layout(mode, width: geometry.size.width, minimumSplitWidth: minimumSplitWidth)
            let split = shown == .split
            let half = geometry.size.width / 2
            VStack(spacing: 0) {
                TemplateStrip(session: session, note: note, palette: ThemePalette(theme))
                HabitStrip(session: session, note: note, palette: ThemePalette(theme))
                    .id(ObjectIdentifier(note))
                if session.externalFile == nil {
                    ReadableFilesStrip(session: session, path: note.path, palette: ThemePalette(theme))
                }
                if shown != .preview { MergeConflictStrip(note: note, palette: ThemePalette(theme)) }
                if shown != .editor, !note.isPlainText {
                    RemoteImagesStrip(session: session, note: note, host: host, palette: ThemePalette(theme))
                }
                #if canImport(AppKit)
                if let palette = findPalette, note.editor.find.isVisible {
                    FindBar(find: note.editor.find, palette: palette)
                }
                #endif
                if let reading {
                    JournalEntryHeader(reading: reading, palette: ThemePalette(theme))
                }
                ZStack(alignment: .leading) {
                    editorView(shown: shown)
                        .frame(width: split ? half : geometry.size.width)
                        .opacity(shown == .preview ? 0 : 1)
                        .allowsHitTesting(shown != .preview)
                        .accessibilityHidden(shown == .preview)
                    if shown != .editor {
                        HStack(spacing: 0) {
                            if split {
                                WindowLine(
                                    .vertical, palette: ThemePalette(theme),
                                    lines: appearance.active(colorScheme, contrast).theme.style.lines)
                            }
                            if note.dataFile == .html, let htmlPreview {
                                htmlPreview(note, PreviewView(controller: host.controller))
                            } else {
                                PreviewView(controller: host.controller)
                            }
                        }
                        .frame(width: split ? half : geometry.size.width)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .frame(maxHeight: .infinity)
                .onChange(of: split, initial: true) {
                    host.editorScrollListenerDidChange = { [self] in installEditorScroll(sync: split) }
                    setScrollSync(split)
                }
                .onChange(of: shown, initial: true) { connectFind(preview: shown == .preview) }
            }
        }
        // No stripe of the colors of the window shows between the surface and its edge.
        .background(ThemePalette(theme).background)
        .onDisappear {
            stopScrollSync()
            note.editor.find.detachPreview()
        }
        .onAppear {
            connectFind(preview: mode == .preview)
            refreshPreview()
        }
        .onChange(of: mode) { old, new in
            #if os(macOS)
            // ⌘E and the switch: the other side lands where this one was (the editor at the selection of the preview)
            host.land(from: old, to: new, editor: note.editor)
            #endif
            #if canImport(UIKit)
            // The keyboard belongs to the editor.
            if mode == .preview {
                UIApplication.shared.sendAction(
                    #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
            #endif
            refreshPreview()
        }
        .onChange(of: previewText) {
            if mode != .editor { host.show(text: previewText, path: note.path) }
        }
        // the tree or an alias changed (the aliases come from the index, after the page was first drawn)
        .onChange(of: session.linkRevision) {
            if mode != .editor { host.updateLinks(root: session.root, note: note.path) }
        }
        .onChange(of: theme) { if mode != .editor { host.applyTheme(theme) } }
        // a snippet was turned on or off, or its file changed (docs/14)
        .onChange(of: session.snippetRevision) { if mode != .editor { host.applyTheme(theme) } }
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

    /// The search of the note (⌘F) looks in the editor, or in the preview when only that is on screen; the preview
    /// is touched only when the search asks for it.
    private func connectFind(preview: Bool) {
        let find = note.editor.find
        let path = note.path
        find.previewSearch = { [weak host] query, caseSensitive, backwards in
            await host?.controller.find(query, caseSensitive: caseSensitive, backwards: backwards, inNote: path)
                ?? false
        }
        find.focusPreview = { [weak host] in host?.controller.focus() }
        find.target = preview ? .preview : .editor
    }

    #if canImport(AppKit)
    private var findPalette: DatePanelPalette? {
        theme.theme.resolved(theme.appearance, accent: theme.accent).map {
            DatePanelPalette(tokens: $0, isDialog: false)
        }
    }
    #endif

    /// The editor that is only hidden (the preview mode) stays mounted, but it must not take any edit: it is
    /// read-only while it is not on screen, whoever gives it the keyboard.
    static func visibleConfiguration(_ configuration: EditorConfiguration, shown: ViewMode) -> EditorConfiguration {
        var result = configuration
        if shown == .preview {
            // Only an editor that is editable otherwise is "read-only because covered"; a note that is
            // read-only for real stays so for the app's own edits too.
            result.isHidden = configuration.isEditable
            result.isEditable = false
        }
        return result
    }

    /// The search the commands of the window (⌘F, ⌘G) drive: none while the note is only covered (by the task view)
    /// and not on screen, so that they never open a bar nobody sees or move the selection of a hidden text.
    public static func searchable(_ find: EditorFind, covered: Bool) -> EditorFind? {
        covered ? nil : find
    }

    /// The editor. Alone under the preview it is hidden for AppKit too: a view that is only transparent keeps its
    /// cursor rects, and its I-beam would flash over the hand of a task circle in the preview above it.
    private func editorView(shown: ViewMode) -> EditorView {
        var base = configuration(theme)
        base.appearance = theme.appearance
        let configuration = Self.visibleConfiguration(base, shown: shown)
        var view = EditorView(session: note.editor, configuration: configuration)
        #if os(macOS)
        view.isObscured = shown == .preview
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
        host.onScrollLine = { [note] line in editor.scroll(toTopLine: note.sourceScrollLine(ofPreviewLine: line)) }
        // The preview starts where the editor is: it is scrolled with its next render, before it is shown.
        host.controller.scrollWithNextRender(toLine: note.previewScrollLine(ofSourceLine: editor.topLine()))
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
        note.editor.onScroll = { [weak host, note] line in
            controller?.scroll(toLine: note.previewScrollLine(ofSourceLine: line))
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
        let card = session.externalFile?.note === note ? session.externalFile : nil
        host.isolate(card != nil, readingFrom: card?.url.deletingLastPathComponent())
        host.applyTheme(theme)
        host.updateLinks(root: session.root, note: note.path)
        host.show(text: previewText, path: note.path)
    }
}
