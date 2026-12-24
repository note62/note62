import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// Settings › Menu Bar › Quick Note: the note the quick note (the icon in the menu bar) writes to. It is a
/// role of the vault, so it is kept in `vault.json`, follows a rename or a move and is the same on every device
/// (docs/09, "Poznámka rychlé poznámky").
struct QuickNoteSection: View {
    let session: VaultSession
    /// Names the vault the setting belongs to.
    let header: Text
    @Environment(\.chrome) private var chrome
    @State private var path = ""
    @State private var choosing = false
    @State private var renaming: RefactorModel?
    @State private var failure: String?

    private var treePath: String? { session.quickNoteTreePath(path) }
    private var exists: Bool { treePath != nil }

    /// A note that only has the role by default (the default name, not stored yet) is stored first, or the role
    /// would stay behind when the note is renamed.
    private func rename() {
        guard let stored = session.adoptedQuickNotePath() else {
            failure = String(localized: "The quick note could not be saved.")
            return
        }
        failure = nil
        path = stored
        renaming = session.quickNoteTreePath(stored).flatMap { session.renameModel(for: $0) }
    }

    var body: some View {
        Section {
            LabeledContent("Quick Note") {
                Text(path.isEmpty ? "" : VaultPath.name(of: path)).lineLimit(1).truncationMode(.middle)
            }
            if !path.isEmpty, !exists {
                Text("The quick note does not exist yet. It is made when the first text is saved.")
                    .foregroundStyle(chrome.muted)
            }
            HStack {
                Spacer()
                Button("Choose Another Note…") { choosing = true }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                Button("Rename…") { rename() }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .disabled(!exists)
            }
            if let failure {
                Text(failure).foregroundStyle(chrome.dangerText)
            }
        } header: {
            header
        } footer: {
            Text("Quick note hint")
        }
        .onAppear { path = session.captureDeskPath }
        .sheet(isPresented: $choosing) {
            HomePageNoteSheet(title: "Choose Quick Note", notesOnly: true, session: session) { chosen in
                failure =
                    session.setQuickNote(chosen) ? nil : String(localized: "The quick note could not be saved.")
                path = session.captureDeskPath
            }
            .environment(\.chrome, chrome)
        }
        .sheet(
            item: $renaming, onDismiss: { path = session.captureDeskPath },
            content: { model in
                RefactorSheet(
                    session: session, model: model, onUnlock: { renaming = nil }, onClose: { renaming = nil }
                )
                .solidPopover()
            })
    }
}
