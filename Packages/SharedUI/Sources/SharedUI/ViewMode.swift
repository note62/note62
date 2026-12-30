import IconKit
import SwiftUI

/// What the middle column shows of the open note (docs/09, docs/04).
public enum ViewMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case editor
    case preview
    case split

    public var id: String { rawValue }

    /// The key under which the window keeps the mode (`@AppStorage`); a part of the app that has no binding to the
    /// window writes it too (#848).
    public static let storageKey = "viewMode"

    /// The names are keys of the string catalog of the app.
    public var title: LocalizedStringKey {
        switch self {
        case .editor: "Editor"
        case .preview: "Preview"
        case .split: "Side by Side"
        }
    }

    public var symbol: AppIcon {
        switch self {
        case .editor: .editLine
        case .preview: .previewView
        case .split: .splitView
        }
    }

    /// ⌘E: editor ↔ preview (side by side goes to the editor, too).
    public var toggled: ViewMode { self == .editor ? .preview : .editor }

    /// ⌘⇧E: side by side ↔ back to the editor.
    public var splitToggled: ViewMode { self == .split ? .editor : .split }
}
