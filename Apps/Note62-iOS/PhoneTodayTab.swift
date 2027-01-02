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
/// time the place is chosen, so it is today's note after midnight too. ``NotesSplitView`` shows it.
struct TodayOpening: ViewModifier {
    let session: VaultSession
    let isActive: Bool
    let returned: Int
    /// How often the person chose Today: only then the note opens to be written in.
    let chosen: Int
    let owner: OpenOwner
    /// There is no folder for the note.
    @Binding var failed: Bool
    @State private var served = 0

    func body(content: Content) -> some View {
        content.task(id: PlaceVisit(isActive: isActive, returned: returned)) {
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
