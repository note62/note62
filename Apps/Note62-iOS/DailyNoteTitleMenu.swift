import SharedUI
import SwiftUI

/// The title of an open note: a long press offers Rename, and Previous Day and Next Day for a daily note. A short tap
/// does nothing.
private struct DailyNoteTitleMenu: ViewModifier {
    let session: VaultSession
    let title: String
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
            // Only where there is something to offer, the title of the system otherwise. It is toolbar content, so
            // the column is not rebuilt when the note changes.
            .toolbar {
                if !items.isEmpty {
                    FlatToolbarItem(placement: .principal) { titleMenu }
                }
            }
            .sheet(item: $refactor, onDismiss: unlockIfAsked) { model in
                RefactorSheet(
                    session: session, model: model, onUnlock: { unlocksAfterRefactor = true },
                    onClose: { refactor = nil }
                )
                .onDialogPalette()
            }
            .sheet(item: $lockFlow) { flow in
                LockFlowSheet(session: session, flow: flow) { lockFlow = nil }.onDialogPalette()
            }
            .noDailyNoteAlert($failed)
    }

    /// The title as the bar draws it. A menu with a primary action opens on a long press only and has no arrow.
    private var titleMenu: some View {
        Menu {
            actionButtons
        } label: {
            Text(verbatim: title)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(1)
                // The bar does not grow further.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        } primaryAction: {
        }
        .buttonStyle(.plain)
        // A title for VoiceOver, not a button; the items are its actions.
        .accessibilityRemoveTraits(.isButton)
        .accessibilityAddTraits(.isHeader)
        .accessibilityActions { actionButtons }
    }

    private var actionButtons: some View {
        ForEach(items.actions, id: \.self) { action in
            switch action {
            case .rename:
                Button("Rename…", icon: .edit) {
                    refactor = session.openNotePath.flatMap { session.renameModel(for: $0) }
                }
            case .previousDay:
                Button("Previous Day", icon: .chevronLeft) { open(-1) }
            case .nextDay:
                Button("Next Day", icon: .chevronRight) { open(1) }
            }
        }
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
    func dailyNoteTitleMenu(_ session: VaultSession, title: String, mode: Binding<ViewMode>) -> some View {
        modifier(DailyNoteTitleMenu(session: session, title: title, mode: mode))
    }

    func noDailyNoteAlert(_ isPresented: Binding<Bool>) -> some View {
        alert("No daily note", isPresented: isPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This vault has no folder for the daily notes.")
        }
    }
}
