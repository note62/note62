import SharedUI
import SwiftUI
import VaultKit

/// Home: the home page of the vault, as the Home button of the Mac.
struct PhoneHomeTab: View {
    let session: VaultSession
    let host: PreviewHost
    @Binding var mode: ViewMode
    let isActive: Bool
    let newNote: NewNotePlace
    let returned: Int

    var body: some View {
        NavigationStack {
            PhoneNoteDestination(session: session, host: host, mode: $mode, isActive: isActive)
                .environment(\.placeName, session.isHomeNoteShown ? String(localized: "Home") : nil)
                .navigationBarTitleDisplayMode(.inline)
                .placeMenuButton()
                .quickCapture(session: session, newNote: newNote, place: .home)
        }
        .task(id: PlaceVisit(isActive: isActive, returned: returned, path: session.homeButtonPath)) {
            guard isActive, let path = session.homeButtonPath else { return }
            session.openFromList(path, besideList: false) { session.openHomeNote() }
        }
    }
}
