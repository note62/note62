import Foundation

@testable import MarkdownKit

/// What the conformance tests compare (issue #172): not whole documents but the blocks and inline elements that the
/// editor and the index depend on, counted per kind. MarkdownKit has no HTML output, so the reference (an HTML
/// output of the spec or of markdown-it) and MarkdownKit's tokens are both reduced to the same counts.
///
/// The keys: `h1`...`h6`, `codeBlock` (fenced and indented), `codeSpan`, `hr`, `quote` (0 or 1: the tokens of
/// MarkdownKit are per line, so the number of quotes is not comparable), `callout`, `item` (list items), `table`,
/// `task` (checkboxes), `em`, `strong`, `del`, `link` (links, autolinks and wikilinks), `image` (images and embeds
/// of images), `mark` (`==x==`), `math` (formulas), `footnote` (references to notes under the line). A key with a count
/// of 0 is left out. The preview's own markup (table of contents, embedded notes, the list of footnotes, blocks of
/// tasks and views) is not counted, see `Web/scripts/conformance-signatures.mjs`.
///
/// Note62 syntax has a place in the signature where the preview renders it as something of its own: a callout is not
/// a quote, a `tasks` or `view` block is not a code block, a task is a checkbox (the spec's `<input>` or the
/// preview's `task-circle` button), a wikilink is a link.
struct ConformanceSignature: Equatable, CustomStringConvertible {
    var counts: [String: Int] = [:]

    static let keys =
        [
            "h1", "h2", "h3", "h4", "h5", "h6", "codeBlock", "codeSpan", "hr", "quote", "callout", "item", "table",
            "task", "em",
        ]
        + ["strong", "del", "link", "image", "mark", "math", "footnote"]

    init(_ counts: [String: Int] = [:]) { self.counts = counts.filter { $0.value > 0 } }

    var description: String {
        counts.isEmpty ? "{}" : counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
    }

    /// The keys in which the two differ, with both counts (`item 2/3`).
    func differences(from other: ConformanceSignature) -> [String] {
        Self.keys.compactMap { key in
            let (a, b) = (counts[key] ?? 0, other.counts[key] ?? 0)
            return a == b ? nil : "\(key) \(a)/\(b)"
        }
    }

    // MARK: From HTML

    private static let patterns: [(key: String, pattern: String)] = [
        ("h1", "<h1[\\s>]"), ("h2", "<h2[\\s>]"), ("h3", "<h3[\\s>]"), ("h4", "<h4[\\s>]"), ("h5", "<h5[\\s>]"),
        ("h6", "<h6[\\s>]"), ("codeBlock", "<pre[^>]*><code[\\s>]"), ("code", "<code[\\s>]"), ("hr", "<hr[\\s/>]"),
        ("quote", "<blockquote[\\s>]"), ("callout", "<(?:div|details) class=\"callout[ \"]"), ("item", "<li[\\s>]"),
        ("table", "<table[\\s>]"),
        ("task", "<input[^>]*type=\"checkbox\"|class=\"task-circle\""), ("em", "<em[\\s>]"),
        ("strong", "<strong[\\s>]"),
        ("del", "<(?:del|s)[\\s>]"), ("link", "<a[\\s>]"), ("image", "<img[\\s>]"),
        ("mark", "<mark[\\s>]"), ("math", "<span class=\"katex\">"), ("footnote", "<sup class=\"footnote-ref\">"),
    ]

    private static let expressions: [(key: String, expression: NSRegularExpression)] = patterns.compactMap { entry in
        (try? NSRegularExpression(pattern: entry.pattern, options: [.caseInsensitive])).map {
            (key: entry.key, expression: $0)
        }
    }

    /// The signature of an HTML output (the reference of the CommonMark and GFM specs, or of markdown-it). Tags that
    /// are only written in the Markdown as raw HTML count too: the same happens on both sides of a comparison only
    /// when MarkdownKit sees them as what they are, so raw HTML is a known difference, not a reason to drop it.
    init(html rendered: String) {
        let html = Self.withoutTagsInAttributes(rendered)
        var counts: [String: Int] = [:]
        let range = NSRange(html.startIndex..., in: html)
        for (key, expression) in Self.expressions {
            counts[key] = expression.numberOfMatches(in: html, range: range)
        }
        counts["codeSpan"] = max((counts["code"] ?? 0) - (counts["codeBlock"] ?? 0), 0)
        counts["code"] = nil
        counts["quote"] = min(counts["quote"] ?? 0, 1)
        self.init(counts)
    }

    private static let startTag = try? NSRegularExpression(
        pattern: "<[a-zA-Z][a-zA-Z0-9-]*(?:\\s+[^\\s\"'>=/]+(?:\\s*=\\s*(?:\"[^\"]*\"|'[^']*'|[^\\s\"'>]+))?)*\\s*/?>")
    private static let quoted = try? NSRegularExpression(pattern: "\"[^\"]*\"|'[^']*'")

    /// `html` with the `<` inside quoted attribute values turned into `&lt;`, so that a tag written in an attribute
    /// (`<a title='<em>'>`) is not counted as an element. The same as `withoutTagsInAttributes` of the script.
    static func withoutTagsInAttributes(_ html: String) -> String {
        guard let startTag, let quoted else { return html }
        var result = ""
        var position = html.startIndex
        for match in startTag.matches(in: html, range: NSRange(html.startIndex..., in: html)).compactMap({
            Range($0.range, in: html)
        }) {
            result += html[position..<match.lowerBound]
            var tag = String(html[match])
            for value in quoted.matches(in: tag, range: NSRange(tag.startIndex..., in: tag)).reversed() {
                guard let range = Range(value.range, in: tag) else { continue }
                tag.replaceSubrange(range, with: tag[range].replacingOccurrences(of: "<", with: "&lt;"))
            }
            result += tag
            position = match.upperBound
        }
        return result + html[position...]
    }

    // MARK: From MarkdownKit

    /// The signature of `text` as MarkdownKit sees it.
    init(markdown text: String) {  // swiftlint:disable:this cyclomatic_complexity
        let document = MarkdownDocument(text)
        var counts: [String: Int] = [:]
        var indentedLines: [Int] = []
        for token in document.tokens {
            switch token.kind {
            case .heading(let level): counts["h\(level)", default: 0] += 1
            case .indentedCode: indentedLines.append(document.line(at: token.range.lowerBound))
            case .inlineCode: counts["codeSpan", default: 0] += 1
            case .thematicBreak: counts["hr", default: 0] += 1
            case .quote: counts["quote"] = 1
            case .callout: break  // counted from the model below
            case .listMarker: counts["item", default: 0] += 1
            case .tableHeader: counts["table", default: 0] += 1
            case .taskCheckbox: counts["task", default: 0] += 1
            case .emphasis: counts["em", default: 0] += 1
            case .strong: counts["strong", default: 0] += 1
            case .strikethrough: counts["del", default: 0] += 1
            case .link, .url, .wikilink, .linkReference: counts["link", default: 0] += 1
            case .image, .imageReference: counts["image", default: 0] += 1
            case .footnoteReference: counts["footnote", default: 0] += 1
            case .highlight: counts["mark", default: 0] += 1
            case .math: counts["math", default: 0] += 1
            default: break
            }
        }
        // A fenced block is one `CodeBlock`; an indented one is the run of its lines (blank lines do not end it).
        // The preview shows a `tasks` or `view` block as a list or a view of its own, not as a code block.
        let fenced = document.codeBlocks.filter { $0.kind != .tasks && $0.kind != .view }.count
        counts["codeBlock"] =
            fenced + Self.runs(of: indentedLines, in: document, infos: MarkdownTokenizer(text).lineInfos)
        counts["callout"] = document.callouts.count
        counts["math"] = (counts["math"] ?? 0) + document.mathBlocks.count
        counts["image"] =
            (counts["image"] ?? 0) + document.links.filter { $0.kind == .embed && $0.targetKind == .image }.count
        self.init(counts)
    }

    /// The indented code lines are blocks of their own when the blank lines or the containers between them differ:
    /// a line that does not continue the quote or the list item of the line before it is outside of it.
    private static func runs(
        of lines: [Int], in document: MarkdownDocument, infos: [MarkdownTokenizer.LineInfo]
    ) -> Int {
        var count = 0
        var previous: Int?
        for line in Set(lines).sorted() {
            var joined = false
            if let previous {
                let sameContainer =
                    infos[previous].stackDepth == infos[line].stackDepth
                    && infos[line].matched >= infos[previous].stackDepth
                let onlyBlank = (previous + 1..<line).allSatisfy { document.lineText($0).allSatisfy(\.isWhitespace) }
                joined = sameContainer && onlyBlank
            }
            if !joined { count += 1 }
            previous = line
        }
        return count
    }
}

// MARK: - Fixtures

/// An example of a spec: `spec.json` of CommonMark, or the same shape for the extensions of GFM.
struct SpecExample: Decodable {
    var markdown: String
    var html: String
    var example: Int
    var section: String
}

/// An example of Note62's own fixtures (`note62-extras.json`): what GitHub has that is not in the GFM spec of 2019
/// (alerts, footnotes, math) and the syntax of Note62 itself. There is no reference output, the expected signature is
/// written down.
struct ExtraExample: Decodable {
    var markdown: String
    var expected: [String: Int]
    var example: Int
    var section: String
}

enum ConformanceFixtures {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/Conformance")

    static func load(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name))
    }

    static func examples(_ name: String) throws -> [SpecExample] {
        try JSONDecoder().decode([SpecExample].self, from: load(name))
    }

    static func extras() throws -> [ExtraExample] {
        try JSONDecoder().decode([ExtraExample].self, from: load("note62-extras.json"))
    }

    static let commonMark = "commonmark-0.31.2-spec.json"
    static let gfm = "gfm-0.29-extensions.json"
}
