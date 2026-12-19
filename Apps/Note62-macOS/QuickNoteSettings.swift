import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// Settings › Folders and Roles › Quick Note: the note the quick note (the icon in the menu bar) writes to. It is a
/// role of the vault, so it is kept in `vault.json`, follows a rename or a move and is the same on every device
/// (docs/09, "Poznámka rychlé poznámky").
struct QuickNoteSection: View {
    let session: VaultSession
    @Environment(\.chrome) private var chrome
    @State private var path = ""
    @State private var choosing = false
    @State private var renaming: RefactorModel?
    @State private var failure: String?

    private var exists: Bool { session.root.item(at: path) != nil }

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
                Button("Rename…") { renaming = session.renameModel(for: path) }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                    .disabled(!exists)
            }
            if let failure {
                Text(failure).foregroundStyle(chrome.dangerText)
            }
        } header: {
            Text("Quick Note")
        } footer: {
            Text("Quick note hint")
        }
        .onAppear { path = session.captureDeskPath }
        .sheet(isPresented: $choosing) {
            HomePageNoteSheet(title: "Choose Quick Note", session: session) { chosen in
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
