import SharedUI
import SwiftUI

/// Applies the default view mode of Settings › General when the person opens a note in the window. It follows
/// `VaultSession.noteOpenCount`, which a rename, a move or a lock of the open note does not change.
struct DefaultViewModeApplier: ViewModifier {
    let session: VaultSession?
    @Binding var viewMode: ViewMode
    @AppStorage(DefaultViewMode.storageKey) private var choice = DefaultViewMode.lastUsed

    func body(content: Content) -> some View {
        content.onChange(of: session?.noteOpenCount) {
            viewMode = choice.mode(current: viewMode)
        }
    }
}
