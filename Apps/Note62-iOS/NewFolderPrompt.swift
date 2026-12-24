import SharedUI
import SwiftUI
import VaultKit

/// Asks for the name of a new folder and makes it (the list of notes and, on the phone, the first screen).
private struct NewFolderPrompt: ViewModifier {
    let folder: String
    let session: VaultSession
    @Binding var asking: Bool
    @State private var name = ""
    @State private var failure: String?

    func body(content: Content) -> some View {
        content
            .onChange(of: asking) { if asking { name = "" } }
            .alert("New Folder", isPresented: $asking) {
                TextField("Name", text: $name)
                Button("Create") { create() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The folder is made in “\(folder.isEmpty ? session.vault.name : VaultPath.name(of: folder))”.")
            }
            .alert(
                "The folder could not be created",
                isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
    }

    private func create() {
        Task {
            do { try await session.makeFolder(named: name, in: folder) } catch {
                failure = ItemText.message((error as? ItemError) ?? .other(error.localizedDescription))
            }
        }
    }
}

extension View {
    func newFolderPrompt(in folder: String, of session: VaultSession, asking: Binding<Bool>) -> some View {
        modifier(NewFolderPrompt(folder: folder, session: session, asking: asking))
    }
}
