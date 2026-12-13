import SharedUI
import SwiftUI

/// Applies the default view mode of Settings › General when a note is newly opened in the window.
struct DefaultViewModeApplier: ViewModifier {
    let session: VaultSession?
    @Binding var viewMode: ViewMode
    @AppStorage(DefaultViewMode.storageKey) private var choice = DefaultViewMode.lastUsed

    func body(content: Content) -> some View {
        content.onChange(of: session?.openNotePath) { old, new in
            viewMode = choice.mode(current: viewMode, previousPath: old, newPath: new)
        }
    }
}
