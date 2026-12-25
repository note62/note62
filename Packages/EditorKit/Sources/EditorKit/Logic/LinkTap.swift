import Foundation

/// The tap on a link in the editor on iOS (docs/03, "Tapping in the editor"): when it opens and which link is under
/// the finger. Free of UIKit; the controller only knows where the glyphs are.
enum LinkTap {
    /// While writing, a tap places the caret; with the keyboard hidden or in a read-only note it opens the link, and
    /// ⌘ with a hardware keyboard opens it always.
    static func opens(isWriting: Bool, isEditable: Bool, command: Bool) -> Bool {
        command || !isWriting || !isEditable
    }

    /// The link that has the character at `index` (not the position behind its end, as a click of the Mac does).
    static func link(at index: Int, in links: [EditorLink]) -> EditorLink? {
        links.first { NSLocationInRange(index, $0.range) }
    }
}
