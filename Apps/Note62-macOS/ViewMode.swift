import SwiftUI

/// What the middle column shows of the open note (docs/09, docs/04).
enum ViewMode: String, CaseIterable, Identifiable {
    case editor
    case preview
    case split

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .editor: "Editor"
        case .preview: "Preview"
        case .split: "Side by Side"
        }
    }

    var symbol: String {
        switch self {
        case .editor: "pencil.line"
        case .preview: "doc.richtext"
        case .split: "rectangle.split.2x1"
        }
    }

    /// ⌘E: editor ↔ preview (side by side goes to the editor, too).
    var toggled: ViewMode { self == .editor ? .preview : .editor }

    /// ⌘⇧E: side by side ↔ back to the editor.
    var splitToggled: ViewMode { self == .split ? .editor : .split }
}

extension FocusedValues {
    @Entry var viewMode: Binding<ViewMode>?
}
