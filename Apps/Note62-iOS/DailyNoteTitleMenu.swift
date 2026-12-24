import SharedUI
import SwiftUI

/// Previous Day and Next Day in the title menu of an open daily note.
private struct DailyNoteTitleMenu: ViewModifier {
    let session: VaultSession
    @Binding var mode: ViewMode
    @State private var failed = false
    @Environment(\.openOwner) private var owner

    func body(content: Content) -> some View {
        content
            // Only a daily note has the menu: an empty one would still show the arrow beside every title. It is
            // toolbar content, so the column is not rebuilt when the note changes.
            .toolbar {
                if session.openDailyNoteDate != nil {
                    ToolbarTitleMenu {
                        Button("Previous Day", icon: .chevronLeft) { open(-1) }
                        Button("Next Day", icon: .chevronRight) { open(1) }
                    }
                }
            }
            .noDailyNoteAlert($failed)
    }

    private func open(_ days: Int) {
        Task {
            let before = session.editorRequestCount
            let path = await OpenOwner.run(owner) { await session.openAdjacentDailyNote(days) }
            failed = path == nil
            // A note that was just created is there to be written in.
            if session.editorRequestCount != before { mode = .editor }
        }
    }
}

extension View {
    func dailyNoteTitleMenu(_ session: VaultSession, mode: Binding<ViewMode>) -> some View {
        modifier(DailyNoteTitleMenu(session: session, mode: mode))
    }

    func noDailyNoteAlert(_ isPresented: Binding<Bool>) -> some View {
        alert("No daily note", isPresented: isPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This vault has no folder for the daily notes.")
        }
    }
}
