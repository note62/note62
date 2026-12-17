import SharedUI
import SwiftUI

/// Applies the default view mode of Settings › General when the person opens a note in the window. It follows
/// `VaultSession.noteOpenCount`, which a rename, a move or a lock of the open note does not change. A new daily
/// note is the exception (`VaultSession.editorRequestCount`): it opens in the editor whatever the default is, so
/// that the person can write at once.
struct DefaultViewModeApplier: ViewModifier {
    let session: VaultSession?
    @Binding var viewMode: ViewMode
    @AppStorage(DefaultViewMode.storageKey) private var choice = DefaultViewMode.lastUsed
    @State private var seenEditorRequests = 0
    @State private var seenSession: ObjectIdentifier?

    func body(content: Content) -> some View {
        content.onChange(of: session?.noteOpenCount) {
            let requests = session?.editorRequestCount ?? 0
            let identity = session.map(ObjectIdentifier.init)
            // Another session (a vault closed or opened) counts from zero: a lower number is no request.
            if identity != seenSession {
                seenSession = identity
                seenEditorRequests = 0
            }
            if requests != seenEditorRequests {
                seenEditorRequests = requests
                viewMode = .editor
            } else {
                viewMode = choice.mode(current: viewMode)
            }
        }
    }
}
