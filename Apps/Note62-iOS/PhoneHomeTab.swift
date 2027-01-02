import SharedUI
import SwiftUI
import VaultKit

/// Home: the home page of the vault, as the Home button of the Mac. ``NotesSplitView`` shows it.
struct HomeOpening: ViewModifier {
    let session: VaultSession
    let isActive: Bool
    let returned: Int

    func body(content: Content) -> some View {
        content.task(id: PlaceVisit(isActive: isActive, returned: returned, path: session.homeButtonPath)) {
            guard isActive, let path = session.homeButtonPath else { return }
            session.openFromList(path, besideList: false) { session.openHomeNote() }
        }
    }
}
