#if canImport(AppKit) || canImport(UIKit)
import CoreGraphics
import Foundation
import MarkdownKit
import ThemeKit

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// An item the app adds to the context menu of the editor (the AI quick actions, docs/08).
public struct EditorMenuItem {
    public var title: String
    public var isEnabled: Bool
    public var action: @MainActor () -> Void

    public init(title: String, isEnabled: Bool = true, action: @escaping @MainActor () -> Void) {
        self.title = title
        self.isEnabled = isEnabled
        self.action = action
    }
}

/// What the app adds to the context menu: a submenu (`title`, `items`) and actions on the note shown in the menu
/// itself (`noteItems`, such as deleting the completed tasks, #1097). Asked every time the menu opens, so the items
/// can follow the selection and the note; an empty part adds nothing.
public struct EditorContextMenu {
    public var title: String
    public var items: [EditorMenuItem]
    public var noteItems: [EditorMenuItem]

    public init(title: String, items: [EditorMenuItem], noteItems: [EditorMenuItem] = []) {
        self.title = title
        self.items = items
        self.noteItems = noteItems
    }
}

/// How the editor looks and behaves; `EditorView` takes it.
public struct EditorConfiguration {
    public var theme: Theme
    /// In points; `nil` is the default of the platform (14 pt on the Mac, 16 pt on iOS).
    public var fontSize: CGFloat?
    /// The width of a line in characters (docs/03: 72 by default), `nil` for the whole width.
    public var lineWidth: Int?
    /// The space left and right of the text and above it, in points; `nil` is the default of the platform.
    public var horizontalMargin: CGFloat?
    public var verticalMargin: CGFloat?
    /// A fixed minimum height of a line in points; `nil` is the height of the font.
    public var lineHeight: CGFloat?
    /// Shows the number of every logical line in a gutter left of the text (macOS).
    public var showsLineNumbers: Bool
    /// Replaces the user's accent color of the theme.
    public var accent: RGBA?
    public var isEditable: Bool
    /// The editor is mounted but covered (the preview mode), so `isEditable` is `false` only to keep the keyboard
    /// out of it. The app's own task edits (a click on a task circle in the preview) still go through, see
    /// ``EditorBuffer/applyAppEdit(_:)``; a note that is read-only for real has `isEditable == false` without this.
    public var isHidden = false
    /// Overrides what a click on the checkbox of a task (and ⌘Enter) does, for example with `TasksKit`, which
    /// also creates the next occurrence of a recurring task. Gets the text and the offset of the checkbox
    /// `[`; `nil` means the default edit.
    public var taskToggle: (@MainActor (NSString, Int) -> TextEdit?)?
    /// An extra submenu of the context menu (macOS), made when the menu opens; `nil` adds nothing.
    public var contextMenu: (@MainActor () -> EditorContextMenu?)?
    /// Shows the text as it is: no Markdown highlighting, no commands, suggestions, chips or checkboxes, the keys
    /// only type. For the files that are not Markdown (a diagram source, docs/03).
    public var isPlainText: Bool
    /// The language of the diagram that the plain text is the source of: it is highlighted (keywords, arrows,
    /// texts, comments). Only with `isPlainText`; `nil` leaves the text in the base style.
    public var diagramLanguage: DiagramLanguage?
    /// The plain text is a CSV file: its `# table` lines at the top are directives of the table (docs/22,
    /// "Editor"): hints, marks and suggestions. Only with `isPlainText`.
    public var isCSV: Bool
    /// The language of a data file (JSON, YAML) that the plain text is: it is highlighted as code. Only with
    /// `isPlainText`; wins over `diagramLanguage`.
    public var codeLanguage: CodeFileLanguage?
    /// The appearance of the text surface when it differs from the one of the window (docs/09, "Plocha poznámky");
    /// `nil` follows the window.
    public var appearance: Appearance?
    /// The color under the text when it is not the background of the theme (an editor inside a box); `nil` is the
    /// theme's.
    public var background: RGBA?

    public init(
        theme: Theme = .note62, fontSize: CGFloat? = nil, lineWidth: Int? = 72, accent: RGBA? = nil,
        isEditable: Bool = true, taskToggle: (@MainActor (NSString, Int) -> TextEdit?)? = nil,
        horizontalMargin: CGFloat? = nil, verticalMargin: CGFloat? = nil, lineHeight: CGFloat? = nil,
        contextMenu: (@MainActor () -> EditorContextMenu?)? = nil, showsLineNumbers: Bool = false,
        isPlainText: Bool = false, diagramLanguage: DiagramLanguage? = nil, isCSV: Bool = false,
        codeLanguage: CodeFileLanguage? = nil,
        appearance: Appearance? = nil, background: RGBA? = nil
    ) {
        self.background = background
        self.isCSV = isCSV && isPlainText
        self.appearance = appearance
        self.contextMenu = contextMenu
        self.theme = theme
        self.fontSize = fontSize
        self.lineWidth = lineWidth
        self.horizontalMargin = horizontalMargin
        self.verticalMargin = verticalMargin
        self.lineHeight = lineHeight
        self.showsLineNumbers = showsLineNumbers
        self.accent = accent
        self.isEditable = isEditable
        self.taskToggle = taskToggle
        self.isPlainText = isPlainText
        self.diagramLanguage = diagramLanguage
        self.codeLanguage = codeLanguage
    }
}

/// What the AppKit and the UIKit editor have in common: the style, the highlighting, the chrome of the layout
/// fragments and the dispatch of commands.
@MainActor
final class EditorCore {
    private(set) var session: EditorSession
    let chrome: EditorChrome
    let highlight: HighlightController
    let fragmentFactory: FragmentFactory
    private(set) var configuration: EditorConfiguration
    private(set) var appearance: Appearance
    /// The URL on the pasteboard, asked for when ⇧⌘K is pressed.
    var clipboardURL: () -> String? = { nil }

    init(storage: NSTextStorage, session: EditorSession, configuration: EditorConfiguration, appearance: Appearance) {
        self.session = session
        self.configuration = configuration
        self.appearance = appearance
        let style = EditorCore.makeStyle(configuration, appearance)
        chrome = EditorChrome(style: style)
        highlight = HighlightController(storage: storage, style: style)
        fragmentFactory = FragmentFactory(chrome: chrome)
        highlight.onCharactersEdited = { [weak self] edited, delta in
            guard let self else { return }
            self.session.textStorageDidEdit(edited, changeInLength: delta, in: highlight.storage.string as NSString)
        }
        highlight.onConflictsChange = { [weak self] conflicts in self?.session.mergeConflicts = conflicts }
        highlight.embeddedTableHeader = { [weak self] target, isWikilink in
            self?.session.tableHeaderProvider?(target, isWikilink)
        }
        highlight.diagramLanguage = configuration.diagramLanguage
        highlight.codeLanguage = configuration.codeLanguage
        highlight.isPlainText = configuration.isPlainText
        highlight.isCSV = configuration.isCSV
        session.isCSVFile = configuration.isCSV
    }

    private static func makeStyle(_ configuration: EditorConfiguration, _ appearance: Appearance) -> EditorStyle {
        EditorStyle(
            theme: configuration.theme, appearance: appearance,
            fontSize: configuration.fontSize ?? EditorStyle.defaultFontSize, accent: configuration.accent,
            lineHeight: configuration.lineHeight, background: configuration.background)
    }

    var style: EditorStyle { chrome.style }

    /// Applies a changed configuration or appearance. Returns `true` when the style changed and the view
    /// has to update its colors and insets.
    @discardableResult
    func update(configuration newConfiguration: EditorConfiguration, appearance newAppearance: Appearance) -> Bool {
        let restyle =
            newConfiguration.theme != configuration.theme || newConfiguration.fontSize != configuration.fontSize
            || newConfiguration.accent != configuration.accent || newAppearance != appearance
            || newConfiguration.lineHeight != configuration.lineHeight
            || newConfiguration.background != configuration.background
        let widthChanged =
            newConfiguration.lineWidth != configuration.lineWidth
            || newConfiguration.horizontalMargin != configuration.horizontalMargin
            || newConfiguration.verticalMargin != configuration.verticalMargin
            || newConfiguration.showsLineNumbers != configuration.showsLineNumbers
        configuration = newConfiguration
        appearance = newAppearance
        highlight.diagramLanguage = newConfiguration.diagramLanguage
        highlight.codeLanguage = newConfiguration.codeLanguage
        highlight.isPlainText = newConfiguration.isPlainText
        highlight.isCSV = newConfiguration.isCSV
        session.isCSVFile = newConfiguration.isCSV
        // A new line width only moves the insets; the view recomputes them in the same place as for a style.
        guard restyle else { return widthChanged }
        let style = EditorCore.makeStyle(newConfiguration, newAppearance)
        chrome.style = style
        highlight.style = style
        return true
    }

    // MARK: Commands

    func edit(for command: EditorCommand, selection: NSRange) -> TextEdit? {
        // Plain text has no commands: Return, Tab and the other keys do what the text view does.
        // Except Tab in a data file: it types spaces, because YAML does not allow a tab in the indentation.
        if configuration.isPlainText, configuration.codeLanguage != nil, command == .indent {
            let indent = "  "
            return TextEdit(
                range: selection, replacement: indent,
                selection: NSRange(location: selection.location + indent.utf16.count, length: 0))
        }
        guard !configuration.isPlainText else { return nil }
        let text = highlight.storage.string as NSString
        if command == .toggleTask, let custom = customToggle(text, at: selection.location) { return custom }
        // Asked before the line kind, which finishes the pending tokenization: with work pending Enter and Tab keep
        // their default (no row is added).
        let isTableEnd =
            (command == .newline || command == .indent)
            && highlight.settledIsLastTableLine(at: selection.location) == true
        let context = EditorContext(
            lineKind: highlight.lineKind(at: selection.location),
            clipboardURL: command == .link ? clipboardURL() : nil, isLastTableLine: isTableEnd)
        return EditorCommands.edit(command, in: text, selection: selection, context: context)
    }

    /// Whether `command` would change anything at `selection`, to grey out a button. It never reads the
    /// pasteboard (a link always makes an edit) and never forces the pending tokenization of a long note: when
    /// the context is not settled yet the answer is yes, and the button works as always when it is tapped.
    func isAvailable(_ command: EditorCommand, selection: NSRange) -> Bool {
        if configuration.isPlainText { return false }
        if command == .link { return true }
        guard let kind = highlight.settledLineKind(at: selection.location) else { return true }
        // The code block is checked with the tokenizer on the whole note when it is made; here it is a guess by
        // the kind of the line, not a read of the note on every move of the caret.
        if command == .insertCodeBlock { return kind == .plain }
        if command == .insertTask {
            return kind == .plain
                && EditorCommands.canInsertTask(in: highlight.storage.string as NSString, selection: selection)
        }
        let text = highlight.storage.string as NSString
        return EditorCommands.edit(command, in: text, selection: selection, context: EditorContext(lineKind: kind))
            != nil
    }

    /// The app may do the toggle of a task itself (a recurring task needs its next occurrence).
    private func customToggle(_ text: NSString, at location: Int) -> TextEdit? {
        guard let toggle = configuration.taskToggle,
            let box = EditorCommands.checkboxStart(in: text, at: location)
        else { return nil }
        return toggle(text, box)
    }

    /// Another session for the same view: the old one keeps the text of the view, the new one shows its own.
    func rebind(to newSession: EditorSession, buffer: any EditorBuffer) {
        guard newSession !== session else { return }
        session.detach(buffer)
        session = newSession
        newSession.isCSVFile = configuration.isCSV
        newSession.attach(buffer)
    }

    /// Remembers the selection for the chips (a chip shows its text while the caret is in it) and tells the
    /// layout which lines to draw again.
    func selectionDidChange(to selection: NSRange, invalidate: (NSRange) -> Void) {
        let old = chrome.selection
        chrome.selection = selection
        session.selection = selection
        let length = highlight.storage.length
        guard length > 0 else { return }
        let string = highlight.storage.string as NSString
        for location in [old.location, selection.location, selection.location + selection.length] {
            invalidate(string.lineRange(for: NSRange(location: min(location, length), length: 0)))
        }
    }

    /// The horizontal inset that centers a column of `lineWidth` characters in a view `width` wide.
    func horizontalInset(forWidth width: CGFloat, minimum: CGFloat) -> CGFloat {
        guard let columns = configuration.lineWidth else { return minimum }
        let content = CGFloat(columns) * style.characterWidth
        return max(minimum, (width - content) / 2)
    }
}
#endif
