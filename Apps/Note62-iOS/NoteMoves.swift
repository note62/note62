import SharedUI
import SwiftUI
import UIKit
import VaultKit

// The ways a note or a folder moves besides the dialog of "Move…": the drag on the iPad and Archive (docs/09).

/// What Archive does with one item, asked for by a row or by the keyboard.
@MainActor
enum ArchiveRequest {
    case move(RefactorModel)
    /// No folder has the role Archive: the user is offered the settings.
    case noFolder
    case refused(String)
    case nothing

    init(path: String, in session: VaultSession) {
        switch session.archiveOffer(for: path) {
        case .available: self = session.archiveModel(for: path).map { .move($0) } ?? .nothing
        case .unavailable(.noFolder): self = .noFolder
        case .unavailable(let block): self = block.message.map { .refused($0) } ?? .nothing
        case .hidden: self = .nothing
        }
    }
}

/// "No folder has the role Archive", with the button that opens the folders and their roles.
private struct ArchiveUnsetAlert: ViewModifier {
    @Binding var isPresented: Bool
    let session: VaultSession
    @State private var showsFolderRoles = false

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $showsFolderRoles) { SettingsSheet(session: session, start: .folders) }
            .alert("The change could not be made", isPresented: $isPresented) {
                Button("Folders and Roles…") { showsFolderRoles = true }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("No folder has the role Archive. Choose one in Settings › Folders and Roles.")
            }
    }
}

/// The dialog and the message of Archive asked for by the keyboard, outside the lists.
private struct ArchiveShortcut: ViewModifier {
    @Binding var model: RefactorModel?
    @Binding var failure: String?
    let session: VaultSession

    func body(content: Content) -> some View {
        content
            .sheet(item: $model) { item in
                RefactorSheet(session: session, model: item) { model = nil }
            }
            .alert(
                "The change could not be made",
                isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
    }
}

/// Drags a note of a list to a folder (the iPad; on the phone the folders and the notes are never on screen together).
struct NoteDrag: ViewModifier {
    let vault: UUID
    let path: String
    var selection: [String] = []

    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            content.draggable(DraggedItem(vault: vault, path: path, selection: selection))
        } else {
            content
        }
    }
}

/// A folder of the first column takes what is dragged onto it (`""` is the vault) and can be dragged itself.
struct FolderDragDrop: ViewModifier {
    let vault: UUID
    let path: String
    @Environment(\.itemActions) private var actions
    @Environment(\.themePalette) private var palette
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom != .pad {
            content
        } else if path.isEmpty {
            target(content)
        } else {
            target(content.draggable(DraggedItem(vault: vault, path: path)))
        }
    }

    private func target(_ content: some View) -> some View {
        content
            .dropDestination(for: DraggedItem.self) { items, _ in
                actions.drop(items, path)
            } isTargeted: {
                isTargeted = $0
            }
            .overlay {
                if isTargeted {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.accent, lineWidth: 2)
                }
            }
    }
}

extension View {
    func archiveUnsetAlert(_ isPresented: Binding<Bool>, in session: VaultSession) -> some View {
        modifier(ArchiveUnsetAlert(isPresented: isPresented, session: session))
    }

    func archiveShortcut(
        _ model: Binding<RefactorModel?>, failure: Binding<String?>, in session: VaultSession
    ) -> some View {
        modifier(ArchiveShortcut(model: model, failure: failure, session: session))
    }
}
