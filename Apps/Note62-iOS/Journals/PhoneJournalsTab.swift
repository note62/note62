import SharedUI
import SwiftUI

/// What the journals of the iPhone push.
private enum PhoneJournalsRoute: Hashable {
    case journal(String)
    case note
}

/// Journals of the iPhone (docs/09): the list, the entries of a journal and the note of an entry, in one stack.
struct PhoneJournalsTab: View {
    let session: VaultSession
    let host: PreviewHost
    @Binding var mode: ViewMode
    let isActive: Bool
    @Binding var memory: NoteTabMemory<AppPlace>
    let returned: Int
    @State private var path: [PhoneJournalsRoute] = []
    @State private var missing = false

    var body: some View {
        NavigationStack(path: $path) {
            JournalsColumn(session: session) { path = [.journal($0)] }
                .placeMenuButton()
                .navigationDestination(for: PhoneJournalsRoute.self) { route in
                    Group {
                        switch route {
                        case .journal(let journal):
                            JournalScreen(
                                session: session, path: journal, isActive: isActive,
                                open: { openEntry($0, of: journal) },
                                moved: { path = $0.map { [.journal($0)] } ?? [] }
                            )
                            .id(journal)
                        case .note:
                            PhoneNoteDestination(session: session, host: host, mode: $mode, isActive: isActive)
                        }
                    }
                    .flatBack()
                }
        }
        .onChange(of: returned) { path = [] }
        .onChange(of: path.last) { if path.last != .note { memory.record(nil, for: .journals) } }
        .onChange(of: isActive) {
            if isActive, memory.path(for: .journals) != nil, path.last != .note { path.append(.note) }
        }
        // The note of the place is gone: back to where it was opened from.
        .onChange(of: memory.path(for: .journals)) {
            if memory.path(for: .journals) == nil, path.last == .note { path.removeLast() }
        }
        .alert("The note no longer exists.", isPresented: $missing) { Button("OK", role: .cancel) {} }
    }

    private func openEntry(_ entry: String, of journal: String) {
        session.openFromList(entry, besideList: false) { session.open(entry) }
        if opened(entry, in: session) {
            path = [.journal(journal), .note]
            memory.record(session.openNotePath, for: .journals)
        } else {
            missing = true
        }
    }
}
