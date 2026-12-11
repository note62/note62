import SwiftUI

/// What the middle column shows of the open note (docs/09, docs/04).
public enum ViewMode: String, CaseIterable, Identifiable, Sendable {
    case editor
    case preview
    case split

    public var id: String { rawValue }

    /// The names are keys of the string catalog of the app.
    public var title: LocalizedStringKey {
        switch self {
        case .editor: "Editor"
        case .preview: "Preview"
        case .split: "Side by Side"
        }
    }

    public var symbol: String {
        switch self {
        case .editor: "pencil.line"
        case .preview: "doc.richtext"
        case .split: "rectangle.split.2x1"
        }
    }

    /// ⌘E: editor ↔ preview (side by side goes to the editor, too).
    public var toggled: ViewMode { self == .editor ? .preview : .editor }

    /// ⌘⇧E: side by side ↔ back to the editor.
    public var splitToggled: ViewMode { self == .split ? .editor : .split }
}
