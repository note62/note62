import Foundation

extension EditorCommands {
    /// The closing character of a typed opening one, for the characters that wrap a selection.
    private static let wrappers: [String: String] = [
        "(": ")", "[": "]", "`": "`", "\"": "\"", "*": "*", "_": "_", "=": "=",
    ]
    /// The characters that are completed without a selection.
    private static let completed: [String: String] = ["(": ")", "[": "]", "`": "`"]

    /// Whether typing `input` can do more than insert it. The platform asks before it looks at the line.
    public static func isPairCharacter(_ input: String) -> Bool {
        wrappers[input] != nil || input == ")" || input == "]"
    }

    private static func character(_ text: NSString, at location: Int) -> String? {
        guard location >= 0, location < text.length else { return nil }
        return text.substring(with: NSRange(location: location, length: 1))
    }

    private static func isWordCharacter(_ value: String?) -> Bool {
        guard let value, let scalar = value.unicodeScalars.first else { return false }
        return CharacterSet.alphanumerics.contains(scalar)
    }

    /// How many `opening` minus `closing` characters are in the line before the caret.
    private static func unbalanced(_ opening: String, _ closing: String, in text: NSString, before caret: Int) -> Int {
        let start = text.lineParts(at: caret).full.location
        let before = text.substring(with: NSRange(location: start, length: caret - start))
        var balance = 0
        for character in before {
            if String(character) == opening {
                balance += 1
            } else if String(character) == closing {
                balance -= 1
            }
        }
        return balance
    }

    static func typed(_ input: String, in text: NSString, selection: NSRange, context: EditorContext) -> TextEdit? {
        guard context.lineKind == .plain || context.lineKind == .table, input.count == 1 else { return nil }
        let caret = selection.location
        if selection.length > 0 {
            // Wraps the selection.
            guard let closing = wrappers[input] else { return nil }
            let selected = text.substring(with: selection)
            return TextEdit(
                range: selection, replacement: input + selected + closing,
                selection: NSRange(location: selection.location + 1, length: selection.length))
        }
        let next = character(text, at: caret)
        let previous = character(text, at: caret - 1)
        // Typing the closing character in front of the one that was completed jumps over it.
        if next == input, let opening = completed.first(where: { $0.value == input })?.key {
            let skips =
                input == "`"
                ? isOddBacktickCount(text, before: caret) : unbalanced(opening, input, in: text, before: caret) > 0
            if skips { return .moveSelection(to: NSRange(location: caret + 1, length: 0)) }
        }
        guard let closing = completed[input] else { return nil }
        // Not in front of a word, and not as the third backtick of a fence.
        if isWordCharacter(next) { return nil }
        if input == "`", previous == "`" { return nil }
        if input == "`", isWordCharacter(previous) { return nil }
        return TextEdit(
            range: selection, replacement: input + closing, selection: NSRange(location: caret + 1, length: 0))
    }

    private static func isOddBacktickCount(_ text: NSString, before caret: Int) -> Bool {
        let start = text.lineParts(at: caret).full.location
        let before = text.substring(with: NSRange(location: start, length: caret - start))
        return before.filter { $0 == "`" }.count % 2 == 1
    }

    static func deleteBackward(in text: NSString, selection: NSRange, context: EditorContext) -> TextEdit? {
        guard selection.length == 0, context.lineKind == .plain || context.lineKind == .table, selection.location > 0,
            let previous = character(text, at: selection.location - 1),
            let next = character(text, at: selection.location),
            completed[previous] == next
        else { return nil }
        return TextEdit(
            range: NSRange(location: selection.location - 1, length: 2), replacement: "",
            selection: NSRange(location: selection.location - 1, length: 0))
    }
}
