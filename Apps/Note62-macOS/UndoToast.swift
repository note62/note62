import SharedUI
import SwiftUI
import ThemeKit

/// The look of the small notices with Undo (a move to the trash, a rename with rewritten links).
///
/// A card as wide as what it says, in the middle over the status bar: a bar across the whole window covered the
/// status bar and drew the eye away from the note.
private struct UndoToast: ViewModifier {
    @Environment(\.chrome) private var chrome

    func body(content: Content) -> some View {
        content
            .padding(.leading, 14)
            .padding(.trailing, 10)
            .padding(.vertical, 8)
            // The card hugs its content, and the frame after it caps what the content is offered: a long name is
            // then cut in the middle and the buttons stay inside the card (and the window).
            .background(chrome.chrome, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(chrome.border))
            .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
            .frame(maxWidth: 560)
            .padding(.horizontal, 16)
            .padding(.bottom, WindowStatusBar.height + 12)
    }
}

extension View {
    func undoToast() -> some View { modifier(UndoToast()) }
}
