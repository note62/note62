import EditorKit
import SharedUI
import SwiftUI
import ThemeKit

/// Middle column: the bar of the tabs, the bar of the note, and the open note in the editor, the preview or both.
struct NoteDetailView: View {
    let session: VaultSession
    @Binding var mode: ViewMode
    @Binding var sidebarVisible: Bool
    @Binding var agentPanelVisible: Bool
    @Binding var inspectorTab: InspectorTab
    let isFullScreen: Bool
    let actions: NoteActions?
    let host: PreviewHost
    @AppStorage(EditorSetting.lineNumbersKey) private var lineNumbers = true
    /// The AI quick actions in the context menu of the editor.
    var contextMenu: (@MainActor () -> EditorContextMenu?)?

    var body: some View {
        VStack(spacing: 0) {
            TabBarView(session: session, sidebarVisible: $sidebarVisible, isFullScreen: isFullScreen)
            NoteBarView(
                session: session, mode: $mode, agentPanelVisible: $agentPanelVisible, inspectorTab: $inspectorTab,
                actions: actions)
            content
            if let note = session.openNote, session.openAttachmentPath == nil, session.taskView == nil {
                StatusBarView(note: note)
            }
        }
        // The preview keeps the text of the last note: it must not outlive the editor of a locked note (⌘L, a
        // closed tab, an attachment shown instead of the note).
        .onChange(of: previewIsHidden, initial: true) { if previewIsHidden { host.clear() } }
        // The column fills the space under the top bar and the tabs start at its top edge, whatever the content is.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var previewIsHidden: Bool {
        session.openView != nil || session.openAttachmentPath != nil || session.openNote == nil
            || session.taskView != nil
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
                TaskViewPanel(session: session, model: taskView)
            }
        }
        // An empty tab must not shrink the column: the bars stay at the top of the window.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var noteContent: some View {
        if let view = session.openView {
            ViewPanel(session: session, model: view)
                .id(view.id)
        } else if let attachment = session.openAttachmentPath {
            AttachmentView(session: session, path: attachment)
        } else if let note = session.openNote {
            NoteWorkspace(session: session, note: note, mode: mode, host: host) { theme in
                // The text of the design (docs/09): 13.5 pt on 24 pt lines, 48 pt from the sides, 28 pt from the top.
                EditorConfiguration(
                    theme: theme.theme, fontSize: 13.5, lineWidth: nil, accent: theme.accent,
                    horizontalMargin: 48, verticalMargin: 28, lineHeight: 24, contextMenu: contextMenu,
                    showsLineNumbers: lineNumbers)
            }
            .id(note.path)
        } else {
            switch session.note {
            case .none, .loaded:
                ContentUnavailableView(
                    "No note selected",
                    systemImage: "doc.text",
                    description: Text("Pick a note in the sidebar or press ⌘N to create a new one.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                    description: Text(NoteFailureText.message(failure)))
            }
        }
    }
}
