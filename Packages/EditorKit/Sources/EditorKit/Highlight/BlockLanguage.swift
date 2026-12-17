import Foundation
import MarkdownKit

/// The language of a fenced code block that the editor highlights beyond the single color of code (docs/03).
enum BlockLanguage: Hashable {
    /// Mermaid, PlantUML or Graphviz: scanned with `DiagramLineScanner`.
    case diagram(DiagramLanguage)
    /// A programming or data language: scanned with `CodeLineScanner`.
    case code(CodeLanguage)
    /// A mind map: the content is Markdown, highlighted as in a note.
    case markmap

    /// The language of the info string of a fence (the first word, case does not matter).
    init?(info: String) {
        if let diagram = DiagramLanguage(info: info) {
            self = .diagram(diagram)
        } else if info.lowercased() == "markmap" {
            self = .markmap
        } else if let code = CodeLanguage(info: info) {
            self = .code(code)
        } else {
            return nil
        }
    }
}

/// The styles of the content of a `markmap` block: Markdown, with the colors of the editor.
enum MarkmapHighlighter {
    /// One line of the block: its range in the note, without the fence and the markers of its containers.
    struct Line {
        var range: Range<Int>
        var text: String
    }

    /// The runs of the lines, by offsets of the note. The lines are tokenized as one Markdown text, so the
    /// frontmatter with the options of the map, headings, lists, links and emphasis get their colors. Colors and
    /// the font weight only: the size of a heading and the chips stay out, the block keeps its layout.
    static func runs(for lines: [Line], in extent: Range<Int>) -> [StyleRun] {
        guard !lines.isEmpty else { return [] }
        var joined = ""
        // Where each line starts in the joined text; a line without terminator gets one.
        var starts: [Int] = []
        var length = 0
        for line in lines {
            starts.append(length)
            var text = line.text
            if text.utf16.last != 0x0A { text += "\n" }
            joined += text
            length += text.utf16.count
        }
        var mapped: [Token] = []
        for token in MarkdownTokenizer(joined).tokens {
            var index = firstLine(starts, containing: token.range.lowerBound)
            while index < lines.count, starts[index] < token.range.upperBound {
                let lower = max(token.range.lowerBound - starts[index], 0)
                let upper = min(token.range.upperBound - starts[index], lines[index].range.count)
                if lower < upper {
                    let base = lines[index].range.lowerBound
                    mapped.append(Token(kind: token.kind, range: (base + lower)..<(base + upper)))
                }
                index += 1
            }
        }
        // By start, the outer token before the inner one: the pieces of a token over several lines come first.
        let ordered = mapped.enumerated().sorted {
            ($0.element.range.lowerBound, $0.offset) < ($1.element.range.lowerBound, $1.offset)
        }.map(\.element)
        return StylePlanner.runs(for: ordered, in: extent).map { run in
            var run = run
            run.style.sizeScale = nil
            run.style.chip = nil
            return run
        }
    }

    /// The index of the last line that starts at or before `offset`.
    private static func firstLine(_ starts: [Int], containing offset: Int) -> Int {
        var low = 0
        var high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] > offset { high = mid } else { low = mid + 1 }
        }
        return max(low - 1, 0)
    }
}
