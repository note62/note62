import Foundation

@testable import EditorKit

/// Text with the selection marked in it: `|` is a caret, `‹…›` a selection. A text with `‸` or `‹` uses `‸`
/// for the caret and `|` is an ordinary character (tables).
struct Marked {
    var text: String
    var selection: NSRange

    static func caretCharacter(for marked: String) -> Character {
        marked.contains("‸") || marked.contains("‹") ? "‸" : "|"
    }

    init(_ marked: String) {
        let caret = Marked.caretCharacter(for: marked)
        var text = ""
        var start: Int?
        var end: Int?
        var length = 0
        for character in marked {
            switch character {
            case caret:
                start = length
                end = length
            case "‹":
                start = length
            case "›":
                end = length
            default:
                text.append(character)
                length += character.utf16.count
            }
        }
        self.text = text
        let from = start ?? 0
        selection = NSRange(location: from, length: (end ?? from) - from)
    }

    init(text: String, selection: NSRange) {
        self.text = text
        self.selection = selection
    }

    func rendered(caret: Character) -> String {
        let units = Array(text.utf16)
        let from = selection.location
        let to = selection.location + selection.length
        func piece(_ range: Range<Int>) -> String { String(decoding: units[range], as: UTF16.self) }
        if selection.length == 0 { return piece(0..<from) + String(caret) + piece(from..<units.count) }
        return piece(0..<from) + "‹" + piece(from..<to) + "›" + piece(to..<units.count)
    }
}

/// Runs a command on marked text and returns the result marked the same way, or `nil` when the key has no
/// special meaning there (the platform does what it would do).
func run(
    _ command: EditorCommand, _ marked: String, kind: LineKind = .plain, today: String = "2026-12-11",
    clipboard: String? = nil
) -> String? {
    let input = Marked(marked)
    let tableEnd =
        kind == .table
        && SyntaxModel(input.text).isLastTableLine(at: input.selection.location, in: input.text as NSString)
    let context = EditorContext(lineKind: kind, today: today, clipboardURL: clipboard, isLastTableLine: tableEnd)
    guard
        let edit = EditorCommands.edit(
            command, in: input.text as NSString, selection: input.selection, context: context)
    else { return nil }
    return Marked(text: edit.applying(to: input.text), selection: edit.selection).rendered(
        caret: Marked.caretCharacter(for: marked))
}
