import SharedUI
import SwiftUI
import VaultKit

/// When a place that shows one note opens it again: when it is chosen, and on a tap on it while it is active.
struct PlaceVisit: Hashable {
    let isActive: Bool
    let returned: Int
    var path: String?
}

/// Today: the daily note, created when it is missing (the same as the command on the Mac). It is opened again every
/// time the place is chosen, so it is today's note after midnight too.
struct PhoneTodayTab: View {
    let session: VaultSession
    let host: PreviewHost
    @Binding var mode: ViewMode
    let isActive: Bool
    let newNote: NewNotePlace
    let returned: Int
    let chosen: Int
    @State private var failed = false
    @State private var served = 0
    @Environment(\.openOwner) private var owner

    var body: some View {
        NavigationStack {
            Group {
                if failed {
                    ContentUnavailableView(
                        "No daily note", icon: .calendarProblem,
                        description: Text("This vault has no folder for the daily notes."))
                } else {
                    PhoneNoteDestination(session: session, host: host, mode: $mode, isActive: isActive)
                        .environment(\.placeName, session.isTodaysNoteShown ? String(localized: "Today") : nil)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .placeMenuButton()
            .quickCapture(session: session, newNote: newNote, place: .today)
            .flatBar()
        }
        .task(id: PlaceVisit(isActive: isActive, returned: returned)) {
            guard isActive else { return }
            failed = false
            let asked = chosen != served
            served = chosen
            let path = await OpenOwner.run(owner) { await session.openDailyNote(forWriting: asked) }
            guard !Task.isCancelled else { return }
            failed = path == nil
        }
    }
}
