import SwiftUI

/// The mode for a note the person opens in a window (Settings › General). A new daily note is the exception
/// (`VaultSession.editorRequestCount`): it opens in the editor whatever the default is, so that the person can write
/// at once. Where the chosen mode does not fit (side by side in a narrow window), `NoteLayoutPolicy.shown` decides
/// what is on screen.
public struct OpenedNoteModeRule {
    private var seenEditorRequests = 0
    private var seenSession: ObjectIdentifier?

    public init() {}

    public mutating func mode(
        current: ViewMode, choice: DefaultViewMode, session: ObjectIdentifier?, editorRequests: Int
    ) -> ViewMode {
        // Another session (a vault closed or opened) counts from zero: a lower number is no request.
        if session != seenSession {
            seenSession = session
            seenEditorRequests = 0
        }
        guard editorRequests == seenEditorRequests else {
            seenEditorRequests = editorRequests
            return .editor
        }
        return choice.mode(current: current)
    }
}

/// Applies the default view mode when the person opens a note in the window. It follows `VaultSession.noteOpenCount`,
/// which a rename, a move or a lock of the open note does not change.
public struct DefaultViewModeApplier: ViewModifier {
    let session: VaultSession?
    @Binding var viewMode: ViewMode
    @AppStorage(DefaultViewMode.storageKey) private var choice = DefaultViewMode.lastUsed
    @State private var rule = OpenedNoteModeRule()

    public init(session: VaultSession?, viewMode: Binding<ViewMode>) {
        self.session = session
        _viewMode = viewMode
    }

    public func body(content: Content) -> some View {
        content.onChange(of: session?.noteOpenCount) {
            viewMode = rule.mode(
                current: viewMode, choice: choice, session: session.map(ObjectIdentifier.init),
                editorRequests: session?.editorRequestCount ?? 0)
        }
    }
}

extension VaultSession {
    /// For a note made to be written in: it opens in the editor whatever the default view mode is. The request is made
    /// before the note opens, so that the default cannot take over afterwards.
    func openingForEditing(_ open: () async -> String?) async -> String? {
        let opened = noteOpenCount
        openRequests.editorCount += 1
        let path = await open()
        // No note was made and nothing else opened: the request must not wait for the next note. A note of a phone tab
        // that is not on screen is only parked (`OpenOwner`): its request waits until the tab opens it.
        if path == nil, noteOpenCount == opened { openRequests.editorCount -= 1 }
        return path
    }
}
