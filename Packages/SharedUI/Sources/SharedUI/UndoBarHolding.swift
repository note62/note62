import SwiftUI

/// The bar of the undo waits while the pointer is over it or VoiceOver is on one of its parts (docs/09, Vrácení).
extension View {
    /// For the whole bar.
    public func holdsUndoBarUnderPointer(_ session: VaultSession) -> some View {
        onHover { session.holdUndoBar(.pointer, $0) }
            .onDisappear { session.holdUndoBar(.pointer, false) }
    }

    /// For each part of the bar that VoiceOver can be on; `part` tells them apart.
    public func holdsUndoBarUnderVoiceOver(_ session: VaultSession, part: Int) -> some View {
        modifier(UndoBarVoiceOverHold(session: session, part: part))
    }
}

private struct UndoBarVoiceOverHold: ViewModifier {
    let session: VaultSession
    let part: Int
    @AccessibilityFocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .accessibilityFocused($isFocused)
            .onChange(of: isFocused) { session.holdUndoBar(.voiceOver(part), isFocused) }
            .onDisappear { session.holdUndoBar(.voiceOver(part), false) }
    }
}
