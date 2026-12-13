import Foundation

/// A part of a note that gets its own vector (docs/17: "poznámky se rozdělí na úseky podle nadpisů").
struct NoteChunk: Sendable, Hashable {
    var ordinal: Int
    /// 0-based line the chunk starts on.
    var line: Int
    /// The headings above the chunk (`A › B`), nil before the first heading.
    var heading: String?
    /// The text without Markdown syntax.
    var text: String
    /// SHA-256 of what is embedded (title, heading and text): the vector of a chunk that did not change is kept.
    var hash: String

    /// What the embedder gets: the title and the heading give the text its context.
    static func embeddedText(title: String, heading: String?, text: String) -> String {
        [title, heading, text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

/// Splits a note into chunks: a new chunk starts at every heading, a section is cut at paragraphs when it is longer
/// than ``maxCharacters`` (a paragraph that is longer is cut at sentences and words).
enum NoteChunker {
    /// The system model reads 256 tokens and ignores the rest; Czech text takes about 2.8 characters per token.
    static let maxCharacters = 700

    /// - Parameters:
    ///   - text: the note as stored.
    ///   - headings: the headings of the note (`line` is 0-based), so that lines in code blocks are not headings.
    ///   - skipThroughLine: the last line of the frontmatter, which is not part of the text.
    static func chunks(
        text: String, title: String, headings: [IndexedHeading], skipThroughLine: Int?
    ) -> [NoteChunk] {
        // The lines are the ones MarkdownKit counts: LF, CRLF (one Character) and CR.
        let lines = text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }
        var headingAt: [Int: IndexedHeading] = [:]
        for heading in headings { headingAt[heading.line] = heading }
        var stack: [(level: Int, text: String)] = []
        var chunks: [NoteChunk] = []
        // A paragraph of several source lines is one text; `starts` tells where each of its lines begins in it.
        var section: [(text: String, starts: [(offset: Int, line: Int)])] = []
        var sectionHeading: String?
        var paragraph: [(line: Int, text: String)] = []

        func finishParagraph() {
            defer { paragraph = [] }
            let joined = paragraph.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if joined.contains(where: \.isLetter) || joined.contains(where: \.isNumber) {
                var offset = 0
                var starts: [(offset: Int, line: Int)] = []
                for line in paragraph {
                    starts.append((offset, line.line))
                    offset += line.text.count + 1
                }
                section.append((joined, starts))
            }
        }
        func finishSection() {
            finishParagraph()
            defer { section = [] }
            var current = ""
            var currentLine = 0
            func emit() {
                guard !current.isEmpty else { return }
                let embedded = NoteChunk.embeddedText(title: title, heading: sectionHeading, text: current)
                chunks.append(
                    NoteChunk(
                        ordinal: chunks.count, line: currentLine, heading: sectionHeading, text: current,
                        hash: sha256Hex(Data(embedded.utf8))))
                current = ""
            }
            for block in section {
                // The pieces are cut at single spaces, so each starts where the one before it ended, plus a space.
                var offset = 0
                for piece in split(block.text) {
                    if !current.isEmpty && current.count + 1 + piece.count > maxCharacters { emit() }
                    if current.isEmpty {
                        currentLine = block.starts.last { $0.offset <= offset }?.line ?? 0
                    } else {
                        current += "\n"
                    }
                    current += piece
                    offset += piece.count + 1
                }
            }
            emit()
        }

        for (number, raw) in lines.enumerated() {
            if let end = skipThroughLine, number <= end { continue }
            if let heading = headingAt[number] {
                finishSection()
                while let last = stack.last, last.level >= heading.level { stack.removeLast() }
                stack.append((heading.level, clean(heading.text)))
                sectionHeading = stack.map(\.text).filter { !$0.isEmpty }.joined(separator: " › ")
                if sectionHeading?.isEmpty == true { sectionHeading = nil }
                continue
            }
            let line = clean(String(raw))
            if line.isEmpty {
                finishParagraph()
            } else {
                paragraph.append((number, line))
            }
        }
        finishSection()
        return chunks
    }

    /// Cuts a paragraph that is longer than the limit at sentence ends, then at spaces.
    private static func split(_ paragraph: String) -> [String] {
        guard paragraph.count > maxCharacters else { return [paragraph] }
        var pieces: [String] = []
        var current = ""
        func add(_ word: Substring) {
            if !current.isEmpty && current.count + 1 + word.count > maxCharacters {
                pieces.append(current)
                current = ""
            }
            current += current.isEmpty ? String(word) : " " + word
        }
        var sentence = ""
        func flushSentence() {
            guard !sentence.isEmpty else { return }
            if !current.isEmpty && current.count + 1 + sentence.count > maxCharacters {
                pieces.append(current)
                current = ""
            }
            if sentence.count > maxCharacters {
                for word in sentence.split(separator: " ") { add(word) }
            } else {
                current += current.isEmpty ? sentence : " " + sentence
            }
            sentence = ""
        }
        for word in paragraph.split(separator: " ") {
            sentence += sentence.isEmpty ? String(word) : " " + word
            if let last = word.last, ".!?".contains(last) { flushSentence() }
        }
        flushSentence()
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    /// One line without the syntax that carries no meaning: list and quote markers, task boxes, link brackets,
    /// emphasis, embeds and comments.
    static func clean(_ line: String) -> String {
        var text = Substring(line.trimmingCharacters(in: .whitespaces))
        // Block markers: quotes, list bullets, numbers, task boxes (in this order, repeated).
        var changed = true
        while changed {
            changed = false
            for marker in [">", "- ", "* ", "+ "] where text.hasPrefix(marker) {
                text = text.dropFirst(marker.count).drop { $0 == " " }
                changed = true
            }
            if text.hasPrefix("[ ] ") || text.hasPrefix("[x] ") || text.hasPrefix("[X] ") {
                text = text.dropFirst(4)
                changed = true
            }
            let digits = text.prefix { $0.isASCII && $0.isNumber }
            if !digits.isEmpty, digits.count < 8, text.dropFirst(digits.count).hasPrefix(". ") {
                text = text.dropFirst(digits.count + 2)
                changed = true
            }
        }
        if text.hasPrefix("```") || text.hasPrefix("~~~") || text.hasPrefix("---") && text.allSatisfy({ $0 == "-" }) {
            return ""
        }
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            let rest = text[index...]
            if rest.hasPrefix("![[") {
                // An embed carries a file name, not text; one that is not closed is just text.
                if let close = rest.range(of: "]]") {
                    index = close.upperBound
                } else {
                    index = text.index(index, offsetBy: 3)
                }
            } else if rest.hasPrefix("[["), let close = rest.range(of: "]]") {
                let inner = rest[rest.index(rest.startIndex, offsetBy: 2)..<close.lowerBound]
                let shown = inner.split(separator: "|", maxSplits: 1).last ?? inner
                result += shown.replacingOccurrences(of: "#", with: " ")
                index = close.upperBound
            } else if rest.hasPrefix("%%"), let close = rest.dropFirst(2).range(of: "%%") {
                index = close.upperBound
            } else if let link = markdownLink(in: rest) {
                result += link.label
                index = link.end
            } else if rest.hasPrefix("==") {
                index = text.index(index, offsetBy: 2)
            } else if "*_`~".contains(text[index]) {
                index = text.index(after: index)
            } else {
                result.append(text[index])
                index = text.index(after: index)
            }
        }
        return result.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
    }

    /// `[label](url)` or `![alt](url)` at the start of `rest`: the label and where the link ends.
    private static func markdownLink(in rest: Substring) -> (label: Substring, end: Substring.Index)? {
        let opening = rest.hasPrefix("![") ? 2 : rest.hasPrefix("[") ? 1 : 0
        guard opening > 0, let label = rest.range(of: "]("), let close = rest.range(of: ")"),
            label.upperBound <= close.lowerBound
        else { return nil }
        return (rest[rest.index(rest.startIndex, offsetBy: opening)..<label.lowerBound], close.upperBound)
    }
}
