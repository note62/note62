import Foundation
import IconKit

/// A button of the bar above the iOS keyboard (docs/09). Which text edit a button makes is `command`, the same
/// `EditorCommand` as the shortcuts of the Mac, so there is one implementation of every edit.
public enum AccessoryAction: String, Sendable, CaseIterable {
    case tag, date, wikiLink, task, codeBlock, indent, outdent, undo, redo
    case bold, italic, link, image
    case dismissKeyboard

    /// The first page and, after a swipe, the second one. Hiding the keyboard is always on the right, outside
    /// the pages.
    public static let pages: [[AccessoryAction]] = [
        [.tag, .wikiLink, .date, .task, .codeBlock, .indent, .outdent, .undo, .redo],
        [.bold, .italic, .link, .image],
    ]

    /// The pages for the file: source text (a diagram, CSV, JSON or YAML) has no Markdown, only Tab, undo and redo.
    public static func pages(isPlainText: Bool) -> [[AccessoryAction]] {
        isPlainText ? [[.indent, .undo, .redo]] : pages
    }

    /// The edit of the button, `nil` for the buttons that are not an edit of the text (undo, redo, hiding the
    /// keyboard: the platform does those).
    public var command: EditorCommand? {
        switch self {
        case .tag: .insertTag
        case .date: .insertDate
        case .wikiLink: .insertWikiLink
        case .task: .insertTask
        case .codeBlock: .insertCodeBlock
        case .indent: .indent
        case .outdent: .outdent
        case .bold: .wrap(.bold)
        case .italic: .wrap(.italic)
        case .link: .link
        case .image: .insertEmbed
        case .undo, .redo, .dismissKeyboard: nil
        }
    }

    /// The text the platform types when the command makes no edit here (a `#` in code is only a `#`), `nil`
    /// when the button does nothing then (and is greyed out).
    public var fallbackText: String? {
        switch self {
        case .tag: "#"
        case .date: "@"
        case .wikiLink: "[["
        case .image: "![["
        case .indent: "\t"
        default: nil
        }
    }

    /// The key of the localized label (the text of the button for VoiceOver).
    public var labelKey: String { "accessory.\(rawValue)" }

    /// The text on the button when it has no symbol; the markup characters themselves.
    public var title: String? {
        switch self {
        case .tag: "#"
        case .date: "@"
        case .wikiLink: "[["
        default: nil
        }
    }

    /// The icon of the button when it has no text.
    public var symbol: AppIcon? {
        switch self {
        case .task: .tasks
        case .codeBlock: .codeBlock
        case .indent: .indent
        case .outdent: .outdent
        case .undo: .undo
        case .redo: .redo
        case .bold: .bold
        case .italic: .italic
        case .link: .link
        case .image: .photo
        case .dismissKeyboard: .keyboardDismiss
        default: nil
        }
    }
}
