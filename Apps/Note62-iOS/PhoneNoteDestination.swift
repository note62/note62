import EditorKit
import SharedUI
import SwiftUI
import VaultKit

/// The note pushed by a place: the editor when the place is on screen, a blank page while another one is.
struct PhoneNoteDestination: View {
    let session: VaultSession
    let host: PreviewHost
    @Binding var mode: ViewMode
    let isActive: Bool
    /// Why the undo of a rename from the title menu could not be done.
    @State private var failure: String?

    var body: some View {
        if isActive {
            NoteOrView(session: session, host: host, mode: $mode)
                // Outside the Notes tab there is no `ItemManagement`: the way back from a rename is offered here.
                .overlay(alignment: .bottom) { RefactorUndoBar(session: session) { failure = $0 } }
                .alert(
                    "The change could not be made",
                    isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
                ) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(failure ?? "")
                }
        } else {
            PhoneNotePlaceholder()
        }
    }
}

/// Stands in for the note column of a tab that is not shown: the open note has one editor, in the tab on screen.
struct PhoneNotePlaceholder: View {
    @Environment(\.themePalette) private var palette

    var body: some View {
        palette.background.ignoresSafeArea()
    }
}
