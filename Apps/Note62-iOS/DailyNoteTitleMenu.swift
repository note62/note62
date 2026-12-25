import SharedUI
import SwiftUI

/// The title menu of an open note: Rename, and Previous Day and Next Day for a daily note.
private struct DailyNoteTitleMenu: ViewModifier {
    let session: VaultSession
    @Binding var mode: ViewMode
    @State private var failed = false
    @Environment(\.openOwner) private var owner
    @Environment(\.placeName) private var placeName
    @State private var refactor: RefactorModel?
    @State private var lockFlow: LockFlow?
    @State private var unlocksAfterRefactor = false

    private var items: NoteTitleMenuItems {
        NoteTitleMenuItems(
            hasNote: session.openNotePath != nil, isDaily: session.openDailyNoteDate != nil,
            showsPlaceName: placeName != nil)
    }

    func body(content: Content) -> some View {
        content
            // Only where there is something to offer: an empty menu would still show the arrow beside the title. It is
            // toolbar content, so the column is not rebuilt when the note changes.
            .toolbar {
                if !items.isEmpty {
                    ToolbarTitleMenu {
                        if items.rename {
                            Button("Rename…", icon: .edit) {
                                refactor = session.openNotePath.flatMap { session.renameModel(for: $0) }
                            }
                        }
                        if items.days {
                            Button("Previous Day", icon: .chevronLeft) { open(-1) }
                            Button("Next Day", icon: .chevronRight) { open(1) }
                        }
                    }
                }
            }
            .sheet(item: $refactor, onDismiss: unlockIfAsked) { model in
                RefactorSheet(
                    session: session, model: model, onUnlock: { unlocksAfterRefactor = true },
                    onClose: { refactor = nil })
            }
            .sheet(item: $lockFlow) { flow in
                LockFlowSheet(session: session, flow: flow) { lockFlow = nil }
            }
            .noDailyNoteAlert($failed)
    }

    private func unlockIfAsked() {
        guard unlocksAfterRefactor else { return }
        unlocksAfterRefactor = false
        lockFlow = .unlockAll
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
