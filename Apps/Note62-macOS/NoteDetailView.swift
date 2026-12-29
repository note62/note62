import EditorKit
import SharedUI
import SwiftUI
import ThemeKit

/// Middle column: the bar of the tabs, the bar of the note, and the open note in the editor, the preview or both.
struct NoteDetailView: View {
    let session: VaultSession
    @Binding var mode: ViewMode
    let sidebarVisible: Bool
    @Binding var agentPanelVisible: Bool
    @Binding var overlay: WindowOverlay?
    let isFullScreen: Bool
    let host: PreviewHost
    /// Tells the left panel where the tabs are (a click on a tab is followed after the tab is activated).
    var activity: PanelActivityMonitor?
    @Environment(\.windowPalettes) private var palettes
    @Environment(\.chrome) private var chrome
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage(EditorSetting.lineNumbersKey) private var lineNumbers = true
    @AppStorage(EditorSetting.fontSizeKey) private var fontSize = TextSize.default
    @AppStorage(EditorSetting.strictLineBreaksKey) private var strictLineBreaks = false
    /// The AI quick actions in the context menu of the editor.
    var contextMenu: (@MainActor () -> EditorContextMenu?)?

    var body: some View {
        VStack(spacing: 0) {
            TabBarView(
                session: session, sidebarVisible: sidebarVisible, agentPanelVisible: $agentPanelVisible,
                isFullScreen: isFullScreen
            )
            .chromeArea(.tabBar)
            .background { if let activity { Color.clear.marksTabBar(for: activity) } }
            // The tasks and the views have neither a path nor modes: no empty bar above them.
            if showsNoteBar { NoteBarView(session: session, mode: $mode) }
            GitSyncNoticeStrip(session: session, palette: ThemePalette(appearance.surface(colorScheme, contrast)))
            content
        }
        // The preview keeps the text of the last note: it must not outlive the editor of a locked note (⌘L, a
        // closed tab, an attachment shown instead of the note).
        .onChange(of: previewIsHidden, initial: true) { if previewIsHidden { host.clear() } }
        .onChange(of: fontSize, initial: true) { host.textSize = TextSize.previewPixels(for: fontSize) }
        .onChange(of: strictLineBreaks, initial: true) { host.strictLineBreaks = strictLineBreaks }
        // "Custom…" of the Repeat menu of the preview: the date picker of the task in the palette of the window.
        .onChange(of: chrome, initial: true) { host.editSchedule = PreviewSchedulePopover.presenter(host, chrome) }
        // The column fills the space under the top bar and the tabs start at its top edge, whatever the content is.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var showsNoteBar: Bool {
        session.taskView == nil && session.openView == nil && session.shownHabitPath == nil
            && session.shownJournalPath == nil && !session.tabs.isEmpty && session.externalFile == nil
    }

    /// The editor settings of a note: the text (docs/09): the size is the setting (13 pt by default); the lines and
    /// the side margins follow from it (23 pt and 48 pt at 13 pt). `ContentMetrics.topInset` (28 pt) from the top,
    /// like the preview and the views. A file from outside the vault is read-only.
    private func editorSettings(_ theme: ActiveTheme, note: OpenNote, readOnly: Bool = false) -> EditorConfiguration {
        EditorConfiguration(
            theme: theme.theme, fontSize: CGFloat(TextSize.clamped(fontSize)), lineWidth: nil,
            accent: theme.accent, isEditable: !readOnly,
            horizontalMargin: TextSize.horizontalMargin(for: fontSize),
            verticalMargin: ContentMetrics.topInset, lineHeight: TextSize.lineHeight(for: fontSize),
            contextMenu: readOnly ? nil : contextMenu, showsLineNumbers: lineNumbers
        ).editing(note)
    }

    /// The color scheme of the note surface (a light page in a dark window, or the other way round).
    private var surfaceScheme: ColorScheme {
        appearance.surface(colorScheme, contrast).appearance == .dark ? .dark : .light
    }

    private var previewIsHidden: Bool {
        session.previewIsHidden
    }

    /// The task view covers the note without removing it: the editor of the note stays alive underneath (it keeps
    /// its undo history, and a task changed in the view is one edit that can be undone after coming back).
    @ViewBuilder private var content: some View {
        ZStack {
            noteContent
                .opacity(session.taskView == nil ? 1 : 0)
                .allowsHitTesting(session.taskView == nil)
                .accessibilityHidden(session.taskView != nil)
            if let taskView = session.taskView {
                // The list is on the page, in the colors of the note surface, like the note it covers.
                TaskViewPanel(session: session, model: taskView)
                    .environment(\.chrome, palettes.palette(for: .taskList))
                    // The native controls (empty states, the text field of a task) follow the page too.
                    .environment(\.colorScheme, surfaceScheme)
            }
        }
    }

    @ViewBuilder private var noteContent: some View {
        if let card = session.externalFile {
            ExternalFileView(session: session, card: card, mode: $mode, host: host) { theme in
                editorSettings(theme, note: card.note, readOnly: true)
            }
        } else if let view = session.openView {
            ViewPanel(session: session, model: view)
                .id(view.id)
                // Table, Kanban and calendar are on the page too: in the colors of the note surface (#897).
                .environment(\.chrome, palettes.palette(for: .viewPanel))
                .environment(\.colorScheme, surfaceScheme)
        } else if let habit = session.shownHabitPath {
            HabitDetailView(session: session, path: habit) { session.open($0) }
                .id(habit)
                // On the page like the views; the detail is shared with iOS and takes the palette of SharedUI.
                .environment(\.themePalette, palettes.palette(for: .viewPanel))
                .environment(\.colorScheme, surfaceScheme)
        } else if let journal = session.shownJournalPath {
            JournalDetail(session: session, path: journal)
                .id(journal)
                .environment(\.themePalette, palettes.palette(for: .viewPanel))
                .environment(\.colorScheme, surfaceScheme)
        } else if let attachment = session.openAttachmentPath {
            AttachmentView(session: session, path: attachment)
        } else if let note = session.openNote {
            NoteWorkspace(session: session, note: note, mode: mode, host: host) { theme in
                editorSettings(theme, note: note)
            } htmlPreview: { note, source in
                AnyView(HTMLPreviewPane(session: session, note: note, source: source))
            }
            .id(note.path)
            .focusedSceneValue(
                \.editorFind, NoteWorkspace.searchable(note.editor.find, covered: session.taskView != nil))
        } else {
            switch session.note {
            case .none, .loaded:
                // No tab is left: the window is empty (docs/09), with a hint in the color of the frame.
                if session.tabs.isEmpty {
                    EmptyWindowView(session: session, overlay: $overlay)
                } else {
                    Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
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
                    icon: .alert,
                    description: Text(NoteFailureText.message(failure)))
            }
        }
    }
}
