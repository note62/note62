import SharedUI
import SwiftUI
import VaultKit

/// An open vault: folders, the notes of a folder and the open note. Three columns on the tablet; on the phone the
/// same `NavigationSplitView` collapses into a stack (folders → notes → note), see docs/09.
struct VaultView: View {
    let session: VaultSession
    let model: AppModel
    /// The folder whose notes the middle column lists (`""` is the top level of the vault).
    @State private var folder = ""
    @State private var column = NavigationSplitViewColumn.sidebar
    @State private var visibility = NavigationSplitViewVisibility.automatic
    @AppStorage("viewMode") private var mode = ViewMode.editor
    @State private var host = PreviewHost()
    @State private var search: VaultSearchModel

    init(session: VaultSession, model: AppModel) {
        self.session = session
        self.model = model
        _search = State(initialValue: VaultSearchModel(session: session))
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $column) {
            FolderColumn(session: session, model: model, search: search, folder: $folder, column: $column)
                .navigationSplitViewColumnWidth(min: 240, ideal: 280, max: 320)
        } content: {
            NoteListColumn(session: session, folder: folder, column: $column)
                .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 400)
        } detail: {
            NoteColumn(session: session, host: host, mode: $mode)
        }
        .onAppear {
            host.showEditor = { mode = .editor }
            // Opening an attachment (a link in a note) comes with the attachments of F5.
            session.attachmentOpener = { _ in }
            session.taskTexts = .localized
            if let path = session.openNotePath { folder = VaultPath.parent(of: path) }
            #if DEBUG
            // Screenshots: `-N62Column content|detail` starts on that column of the phone stack, `-N62Columns all`
            // shows all three columns of the tablet.
            if UserDefaults.standard.string(forKey: "N62Columns") == "all" { visibility = .all }
            if let name = UserDefaults.standard.string(forKey: "N62Column") {
                column = name == "detail" ? .detail : .content
            }
            #endif
        }
        // The list of notes follows the note that was opened from a link or from the search.
        .onChange(of: session.openNotePath) {
            if let path = session.openNotePath { folder = VaultPath.parent(of: path) }
        }
        .onChange(of: session.indexRevision) { search.refresh() }
        .onChange(of: session.searchRevision) { search.refresh() }
    }
}
