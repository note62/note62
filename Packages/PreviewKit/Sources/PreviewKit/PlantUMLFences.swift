import Foundation

extension PlantUMLIncludeResolver {
    /// An open fence of a Markdown block of code.
    struct Fence {
        var character: Character
        var length: Int
        var isPlantUML: Bool
    }

    /// The lines of every ```` ```plantuml ```` (or `~~~`) block of a Markdown text, each block apart, as the page sees
    /// them: without the `>` of a quote or a callout and without the indentation of a list. Other blocks are skipped
    /// (what is written in them is code that the note shows, not a diagram).
    static func plantUMLBlocks(in text: String) -> [[Substring]] {
        var blocks: [[Substring]] = []
        var open: Fence?
        var current: [Substring] = []
        for raw in lines(of: text) {
            let line = withoutQuoteMarks(raw)
            if let fence = open {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.count >= fence.length, trimmed.allSatisfy({ $0 == fence.character }) {
                    if fence.isPlantUML { blocks.append(current) }
                    open = nil
                    current = []
                } else if fence.isPlantUML {
                    current.append(line)
                }
            } else if let opening = fenceOpening(line) {
                open = opening
                current = []
            }
        }
        if let fence = open, fence.isPlantUML { blocks.append(current) }
        return blocks
    }

    /// The fence that a line opens (after an optional list marker), `nil` when it opens none.
    private static func fenceOpening(_ line: Substring) -> Fence? {
        var rest = line.drop { $0 == " " || $0 == "\t" }
        if let marker = rest.first, "-*+".contains(marker), rest.dropFirst().first == " " {
            rest = rest.dropFirst().drop { $0 == " " || $0 == "\t" }
        } else {
            let digits = rest.prefix { $0.isNumber }
            let after = rest.dropFirst(digits.count)
            if !digits.isEmpty, let dot = after.first, dot == "." || dot == ")", after.dropFirst().first == " " {
                rest = after.dropFirst().drop { $0 == " " || $0 == "\t" }
            }
        }
        guard let character = rest.first, character == "`" || character == "~" else { return nil }
        let length = rest.prefix { $0 == character }.count
        guard length >= 3 else { return nil }
        let info = rest.dropFirst(length).trimmingCharacters(in: .whitespaces)
        if character == "`", info.contains("`") { return nil }
        let language = info.split(whereSeparator: { $0 == " " || $0 == "\t" }).first?.lowercased()
        return Fence(character: character, length: length, isPlantUML: language == "plantuml")
    }
}
