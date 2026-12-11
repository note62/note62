import Foundation
import MarkdownKit

// MARK: Finding blocks in a note

/// A fenced code block with the info string `view` found in a note.
public struct ViewBlock: Sendable, Hashable {
    /// 0-based line of the opening fence.
    public let startLine: Int
    /// 0-based line of the closing fence; for a block that is never closed (it runs to the end of the note, as
    /// in CommonMark) the last line of the note.
    public let endLine: Int
    /// The parsed definition, or the first error. Error lines are relative to the body: line 1 of the error is
    /// the note line `startLine + 1`.
    public let definition: Result<ViewDefinition, ViewDefinitionError>

    /// Finds the `view` blocks of a note, in order. A fence is a line of at least three backticks or tildes
    /// indented by up to three spaces; the info string must be exactly `view`. The closing fence uses the same
    /// character, is at least as long and has nothing after it but spaces, so a longer outer fence can show a
    /// `view` block as an example (the inner one is not found). Fences inside blockquotes, list items and `%% %%`
    /// comments are not recognized, as for `tasks` blocks.
    public static func find(in note: String) -> [ViewBlock] {
        let lines = TextLines.split(note).map(\.content)
        // Lines that start inside a `%% %%` comment (the line of the opening `%%` itself starts before it).
        var hidden = Set<Int>()
        if note.contains("%%") {
            for comment in MarkdownDocument(note).comments where comment.location.lines.count > 1 {
                hidden.formUnion((comment.location.lines.lowerBound + 1)...comment.location.lines.upperBound)
            }
        }
        var blocks: [ViewBlock] = []
        var number = 0
        while number < lines.count {
            guard !hidden.contains(number), let open = fence(lines[number]) else {
                number += 1
                continue
            }
            var closing: Int?
            var candidate = number + 1
            while candidate < lines.count {
                if closes(lines[candidate], open) {
                    closing = candidate
                    break
                }
                candidate += 1
            }
            let close = closing ?? max(number, lines.count - 1)
            if open.info == "view" {
                let body = Array(lines[(number + 1)..<(closing ?? lines.count)])
                blocks.append(
                    ViewBlock(startLine: number, endLine: close, definition: ViewDefinition.parse(lines: body)))
            }
            number = close + 1
        }
        return blocks
    }

    private static func closes(_ line: String, _ open: Fence) -> Bool {
        guard let found = fence(line) else { return false }
        return found.char == open.char && found.length >= open.length && found.info.isEmpty
    }

    private struct Fence {
        var char: Character
        var length: Int
        var info: String
    }

    private static func fence(_ line: String) -> Fence? {
        let spaces = line.prefix(while: { $0 == " " }).count
        let body = line.dropFirst(spaces)
        guard spaces <= 3, let char = body.first, char == "`" || char == "~" else { return nil }
        let length = body.prefix(while: { $0 == char }).count
        guard length >= 3 else { return nil }
        let info = body.dropFirst(length)
        if char == "`", info.contains("`") { return nil }
        return Fence(char: char, length: length, info: info.trimmingCharacters(in: .whitespaces))
    }
}
