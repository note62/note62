import Foundation
import MarkdownKit

/// What the preview shows of one source line, with where each shown character is in the source (docs/04, "Výběr a
/// vstup do editace"). The preview does not show comments (`%% … %%`), the delimiters of emphasis, the brackets and
/// the addresses of links and images, the target of a wikilink that has an alias, nor the markers of a list, a quote, a
/// heading or a task; the text of inline code it shows as written. What is syntax and what is text is decided by the
/// tokenizer of `MarkdownKit`, the same that colors the editor, so the words of the page and the words found here
/// are the same ones, and there is no rule of its own for any of the cases.
struct VisibleLine {
    /// The shown text of the line.
    let text: NSString
    /// The pieces of the source the text is made of, in order: where each starts in the source and how long it is.
    /// `shown` is what stands for the piece when it is not the source itself (a character that an entity is for).
    private let pieces: [Piece]

    /// A piece of the source: where it starts, how long it is and, when something else stands for it, that.
    struct Piece {
        var source: Int
        var length: Int
        var shown: String?
    }

    /// What is cut out of the line: ranges that are not shown and ranges that something else stands for.
    struct Plan {
        var hidden: [Range<Int>] = []
        var replacements: [Replacement] = []
        /// The line is the first line of a task: the page draws its date, priority and repeat as chips.
        var isTask = false
        /// What is code, an address or a formula: written as it is, chips are not looked for in it.
        var literal: [Range<Int>] = []
    }

    struct Replacement {
        var range: Range<Int>
        var text: String
    }

    /// What the text writes differently from what the page shows.
    struct Written {
        var escapes: [Range<Int>] = []
        var escaped = Set<Int>()
        var entities: [Replacement] = []
    }

    /// The words of the page: a run of letters, numbers and `_` (`Web/src/selection.js`).
    private static let words = try? NSRegularExpression(pattern: "[\\p{L}\\p{N}_]+")

    /// What the preview shows of the text a token covers.
    enum Role: Equatable {
        /// The text as written.
        case text
        /// Nothing: syntax, or something that is not text of the page.
        case nothing
        /// Only the label of the link (`linkText`): the brackets and the address are not shown.
        case label
        /// A wikilink: its target is shown, unless it has an alias (`[[target|alias]]`), which is shown instead.
        case aliasable
        /// The destination of a link definition: not shown, unless a link around it takes care of it.
        case destination
        /// `[label]: address` is not shown at all; the `[^note]:` of a footnote is not, but its text is.
        case definition
    }

    /// What the preview shows of each kind of token. Every kind is named, so that a new one cannot pass unnoticed.
    static func role(of kind: TokenKind) -> Role {
        switch kind {
        case .frontmatter, .frontmatterDelimiter, .frontmatterKey: .nothing
        case .heading, .codeBlock, .indentedCode, .quote, .callout, .taskText: .text
        case .tableHeader, .tableRow, .tableSeparator: .text
        case .headingMarker, .codeFence, .codeLanguage, .quoteMarker, .calloutMarker, .listMarker: .nothing
        case .taskCheckbox, .tableDelimiter, .thematicBreak, .toc, .comment, .syntaxMarker: .nothing
        case .emphasis, .strong, .strikethrough, .highlight, .inlineCode: .text
        case .url, .tag, .date, .priority, .badge, .linkText: .text
        // as before it had a token: written out
        case .inlineHTML: .text
        case .badgeAttributes, .blockID: .nothing
        // a formula is drawn, not written out: its source is not text of the page
        case .math, .mathBlock: .nothing
        // a picture and an embedded file or note are not text of the line, and a footnote mark shows a number
        case .image, .embed, .imageReference, .footnoteReference: .nothing
        case .link, .linkReference: .label
        case .wikilink: .aliasable
        case .linkTarget: .destination
        case .linkDefinition: .definition
        }
    }

    /// The line that starts at the offset `start` of `source`.
    init(lineAt start: Int, in source: NSString) {
        var end = NSMaxRange(source.lineRange(for: NSRange(location: start, length: 0)))
        while end > start, [10, 13].contains(source.character(at: end - 1)) { end -= 1 }
        let line = start..<end
        var plan = Self.plan(in: line, of: source)
        var built = Self.build(plan, line: line, of: source)
        if plan.isTask {
            // the chips of a task are looked for in the text that is shown, as the page looks in its text
            // (what is code or an address is no text of the page: no chip is made of it, and the first date is the
            // first one that is)
            let chips = Self.chipRanges(in: built.text as String) { shown in
                !plan.literal.contains { $0.contains(Self.offset(in: built.pieces, ofShown: shown.lowerBound)) }
            }.map { shown in
                Self.offset(
                    in: built.pieces, ofShown: shown.lowerBound)..<Self.offset(
                        in: built.pieces, ofShown: shown.upperBound - 1, after: true)
            }
            if !chips.isEmpty {
                plan.hidden = Self.merged(plan.hidden + chips)
                built = Self.build(plan, line: line, of: source)
            }
        }
        pieces = built.pieces
        text = built.text as NSString
    }

    /// The pieces of the source and the text they make, for what is cut out of the line.
    private static func build(_ plan: Plan, line: Range<Int>, of source: NSString) -> (pieces: [Piece], text: String) {
        var pieces: [Piece] = []
        var shown = ""
        var at = line.lowerBound
        // what is cut out of the source (nothing, or the character an entity is for), in order
        let cuts =
            (plan.hidden.map { ($0, String?.none) } + plan.replacements.map { ($0.range, String?.some($0.text)) })
            .sorted { $0.0.lowerBound < $1.0.lowerBound }
        for (range, replacement) in cuts + [(line.upperBound..<line.upperBound, nil)] {
            if range.lowerBound > at {
                pieces.append(Piece(source: at, length: range.lowerBound - at, shown: nil))
                shown += source.substring(with: NSRange(location: at, length: range.lowerBound - at))
            }
            if let replacement, range.lowerBound >= at {
                pieces.append(Piece(source: range.lowerBound, length: range.count, shown: replacement))
                shown += replacement
            }
            at = max(at, range.upperBound)
        }
        return (pieces, shown)
    }

    /// The ranges of the line that are not shown, ordered and not overlapping.
    private static func plan(in line: Range<Int>, of source: NSString) -> Plan {
        guard !line.isEmpty else { return Plan() }
        let tokenizer = MarkdownTokenizer(source as String)
        let tokens = tokenizer.tokens(in: line)
        var hidden: [Range<Int>] = []
        func hide(_ range: Range<Int>) {
            let clipped = max(range.lowerBound, line.lowerBound)..<min(range.upperBound, line.upperBound)
            if !clipped.isEmpty { hidden.append(clipped) }
        }
        for token in tokens {
            switch role(of: token.kind) {
            case .text:
                break
            case .nothing:
                // a picture has no text of the page, and an embedded note brings content of its own that belongs to no
                // line of this one (a file or an unresolved embed shows its name, which the line cannot tell apart)
                hide(token.range)
            case .label:
                // only the label of a link is shown: everything else of it, the address too, is not
                let label = inside(token, tokens, kind: .linkText)
                hide(token.range.lowerBound..<(label?.lowerBound ?? token.range.upperBound))
                if let label { hide(label.upperBound..<token.range.upperBound) }
            case .aliasable:
                // the target is not shown when the link has an alias (`[[target|alias]]`)
                let alias = inside(token, tokens, kind: .linkText)
                if alias != nil, let target = inside(token, tokens, kind: .linkTarget) { hide(target) }
            case .destination:
                // the destination of a link is dealt with by the link; one that stands alone is a definition's
                let owned = tokens.contains { owner in
                    owner != token && owner.range.lowerBound <= token.range.lowerBound
                        && owner.range.upperBound >= token.range.upperBound
                        && [Role.label, .aliasable, .nothing].contains(role(of: owner.kind))
                }
                if !owned { hide(token.range) }
            case .definition:
                let head = NSRange(location: token.range.lowerBound, length: min(2, token.range.count))
                let isFootnote = source.substring(with: head) == "[^"
                // a footnote that nothing refers to is not drawn at all
                let isUsed = isFootnote && isReferenced(token.range, in: source, tokenizer)
                hide(isFootnote && isUsed ? token.range : token.range.lowerBound..<line.upperBound)
            }
        }
        hidden += commentRanges(in: line, source, tokenizer).filter { !isEscaped($0.lowerBound, in: source) }
        // what the text itself writes differently from what it shows: an escape and an entity, not in code
        let literal: Set<TokenKind> = [.inlineCode, .codeBlock, .indentedCode, .url, .math, .mathBlock]
        let kept = merged(hidden + tokens.filter { literal.contains($0.kind) }.map(\.range))
        let written = escapesAndEntities(in: line, of: source, outside: kept)
        // a tag whose `<` is escaped is the text of a tag, not a tag
        hidden += htmlTags(in: line, of: source, tokens: tokens).filter { !isEscaped($0.lowerBound, in: source) }
        // the text of a note in a line (`^[text]`) is drawn with the footnotes, not in the line
        let notes = inlineNotes(in: line, of: source, outside: kept)
        // what a task shows as chips (its date, priority, repeat, done date) the page makes up, so it is not text
        let isTask = tokens.contains { if case .taskCheckbox = $0.kind { true } else { false } }
        return Plan(
            hidden: merged(hidden + written.escapes + notes), replacements: written.entities, isTask: isTask,
            literal: kept)
    }

    /// The range of the first token of `kind` that lies inside `outer`.
    private static func inside(_ outer: Token, _ tokens: [Token], kind: TokenKind) -> Range<Int>? {
        tokens.first {
            $0.kind == kind && $0.range.lowerBound >= outer.range.lowerBound
                && $0.range.upperBound <= outer.range.upperBound
        }?.range
    }

    /// The tags of raw HTML (`<span class="c">`, `</b>`): the page draws what they make, not them. Code, an address in angle
    /// brackets and a comment hold `<` as the text it is.
    private static func htmlTags(in line: Range<Int>, of source: NSString, tokens: [Token]) -> [Range<Int>] {
        guard let tag = try? NSRegularExpression(pattern: "</?[A-Za-z][^<>\\n]*>") else { return [] }
        let literal: Set<TokenKind> = [.inlineCode, .codeBlock, .indentedCode, .url, .comment]
        let inLine = NSRange(location: line.lowerBound, length: line.count)
        return tag.matches(in: source as String, range: inLine).compactMap { match in
            let range = match.range.location..<NSMaxRange(match.range)
            let inLiteral = tokens.contains { literal.contains($0.kind) && $0.range.overlaps(range) }
            return inLiteral ? nil : range
        }
    }

    /// The parts of the line that are in an HTML comment (`<!-- … -->`, which may start on an earlier line and go on
    /// over later ones): the page does not draw them. A comment in code is text as written.
    private static func commentRanges(in line: Range<Int>, _ s: NSString, _ md: MarkdownTokenizer) -> [Range<Int>] {
        guard let comment = try? NSRegularExpression(pattern: "<!--[\\s\\S]*?-->") else { return [] }
        let code: Set<TokenKind> = [.inlineCode, .codeBlock, .indentedCode]
        return comment.matches(in: s as String, range: NSRange(location: 0, length: s.length)).compactMap {
            let range = $0.range.location..<NSMaxRange($0.range)
            guard range.overlaps(line) else { return nil }
            let inCode = md.tokens(in: range.lowerBound..<(range.lowerBound + 1)).contains {
                code.contains($0.kind)
            }
            return inCode ? nil : range
        }
    }

    /// Is the footnote of the definition `marker` (`[^name]:`) referred to by a `[^name]` that is no definition and is
    /// drawn (not in code, a comment or the frontmatter)?
    private static func isReferenced(_ marker: Range<Int>, in source: NSString, _ md: MarkdownTokenizer) -> Bool {
        let name = source.substring(with: NSRange(location: marker.lowerBound, length: marker.count - 1))
        let hidden: Set<TokenKind> = [.inlineCode, .codeBlock, .indentedCode, .comment, .frontmatter]
        var from = 0
        while from < source.length {
            let found = source.range(of: name, range: NSRange(location: from, length: source.length - from))
            if found.location == NSNotFound { return false }
            let after = NSMaxRange(found)
            from = after
            if after < source.length, source.character(at: after) == 0x3A { continue }
            let drawn = !md.tokens(in: found.location..<(found.location + 1)).contains {
                hidden.contains($0.kind)
            }
            if drawn { return true }
        }
        return false
    }

    /// The backslashes that escape a punctuation character (the page does not show them) and the entities (`&amp;`,
    /// `&#65;`) with the text they stand for, in what is not code, an address or a formula (`outside` is what is not to
    /// be touched). A backslash at the end of the line is the mark of a line break.
    private static func escapesAndEntities(in line: Range<Int>, of source: NSString, outside: [Range<Int>]) -> Written {
        func isKept(_ index: Int) -> Bool { outside.contains { $0.contains(index) } }
        var written = Written()
        var index = line.lowerBound
        while index < line.upperBound {
            if source.character(at: index) == 0x5C, !isKept(index) {
                let next = index + 1
                if next == line.upperBound {
                    written.escapes.append(index..<next)
                } else if isEscapable(source.character(at: next)) {
                    written.escapes.append(index..<next)
                    written.escaped.insert(next)
                    index = next
                }
            }
            index += 1
        }
        let found =
            entityPattern?.matches(
                in: source as String, range: NSRange(location: line.lowerBound, length: line.count)) ?? []
        for match in found where !written.escaped.contains(match.range.location) && !isKept(match.range.location) {
            let name = source.substring(
                with: NSRange(location: match.range.location + 1, length: match.range.length - 2))
            if let text = decodeEntity(name) {
                written.entities.append(Replacement(range: match.range.location..<NSMaxRange(match.range), text: text))
            }
        }
        return written
    }

    private static func isEscapable(_ unit: unichar) -> Bool {
        Unicode.Scalar(unit).map { asciiPunctuation.contains(Character($0)) } ?? false
    }

    /// The characters a backslash escapes (CommonMark).
    private static let asciiPunctuation = Set("!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~")

    /// Is the character at `index` escaped: an odd number of backslashes right before it?
    private static func isEscaped(_ index: Int, in source: NSString) -> Bool {
        var count = 0
        var at = index - 1
        while at >= 0, source.character(at: at) == 0x5C {
            count += 1
            at -= 1
        }
        return count % 2 == 1
    }

    /// The `^[text]` notes of the line, not in code or a formula, and not escaped. The brackets in the text are balanced
    /// the way the renderer reads a label: a backslash takes the next character, a code span is skipped, `[` opens one.
    private static func inlineNotes(in line: Range<Int>, of source: NSString, outside: [Range<Int>]) -> [Range<Int>] {
        var notes: [Range<Int>] = []
        var index = line.lowerBound
        while index + 1 < line.upperBound {
            defer { index += 1 }
            guard source.character(at: index) == 0x5E, source.character(at: index + 1) == 0x5B else { continue }
            if isEscaped(index, in: source) || outside.contains(where: { $0.contains(index) }) { continue }
            if let end = labelEnd(from: index + 2, upTo: line.upperBound, in: source) {
                notes.append(index..<(end + 1))
                index = end
            }
        }
        return notes
    }

    /// The index of the `]` that closes a label whose text starts at `start`, nil when the line ends first.
    private static func labelEnd(from start: Int, upTo end: Int, in source: NSString) -> Int? {
        var depth = 1
        var index = start
        while index < end {
            switch source.character(at: index) {
            case 0x5C:
                index += 1
            case 0x60:
                // a code span: from its backticks to the next run of exactly as many; without one it is text
                let ticks = backtickRun(at: index, upTo: end, in: source)
                index =
                    codeSpanEnd(from: index, ticks: ticks, upTo: end, in: source).map { $0 - 1 } ?? index + ticks - 1
            case 0x5B:
                depth += 1
            case 0x5D:
                depth -= 1
                if depth == 0 { return index }
            default:
                break
            }
            index += 1
        }
        return nil
    }

    /// The number of backticks in the run that starts at `index`.
    private static func backtickRun(at index: Int, upTo end: Int, in source: NSString) -> Int {
        var count = 0
        while index + count < end, source.character(at: index + count) == 0x60 { count += 1 }
        return count
    }

    /// The end (exclusive) of the code span opened by the `ticks` backticks at `index`: the next run of exactly as many (a
    /// longer or a shorter run is not its end, as `CodeSpans` of MarkdownKit and `Web/src/code-spans.js` have it).
    private static func codeSpanEnd(from index: Int, ticks: Int, upTo end: Int, in source: NSString) -> Int? {
        var at = index + ticks
        while at < end {
            if source.character(at: at) == 0x60 {
                let run = backtickRun(at: at, upTo: end, in: source)
                if run == ticks { return at + run }
                at += run
            } else {
                at += 1
            }
        }
        return nil
    }

    /// The date (the first one), the priority, the repeat and the done date of a task in its shown text, as ranges of it:
    /// the page draws them as chips (and words them its own way).
    private static func chipRanges(in shown: String, accepts: (Range<Int>) -> Bool) -> [Range<Int>] {
        let whole = NSRange(location: 0, length: (shown as NSString).length)
        var chips: [Range<Int>] = []
        for (pattern, once) in chipPatterns {
            guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                continue
            }
            for match in expression.matches(in: shown, range: whole) {
                let range = match.range.location..<NSMaxRange(match.range)
                guard accepts(range) else { continue }
                chips.append(range)
                if once { break }
            }
        }
        return chips
    }

    /// The patterns of the chips of a task (`Web/src/task-grammar.json`) and whether only the first match is a chip.
    private static let chipPatterns: [(String, Bool)] = [
        (
            "(?<![\\w@])@(\\d{4}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\\d|3[01]))"
                + "(?: ((?:[01]?\\d|2[0-3]):[0-5]\\d))?(?=$|[\\s,;.)])",
            true
        ),
        ("(?<=^|\\s)(!{1,3})(?=\\s|$)", false),
        (
            "(?<=^|\\s)every (?:\\d+ )?(?:day|week|month|year)s?(?=$|[\\s,;.)])|"
                + "(?<=^|\\s)every (?:mon|tue|wed|thu|fri|sat|sun)(?:,(?:mon|tue|wed|thu|fri|sat|sun))*(?=$|[\\s,;.)])",
            false
        ),
        ("(?<=^|\\s)done:(\\d{4}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\\d|3[01]))(?=$|[\\s,;.)])", false),
    ]

    private static let entityPattern = try? NSRegularExpression(
        pattern: "&(?:#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[A-Za-z][A-Za-z0-9]{1,31});")

    /// The text of the entity `name` (without `&` and `;`), nil when it is not one.
    private static func decodeEntity(_ name: String) -> String? {
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let value =
                digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
            guard let value else { return nil }
            return String(Unicode.Scalar(value).map(Character.init) ?? "\u{FFFD}")
        }
        return HTMLEntities.decode(name)
    }

    private static func merged(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, range.lowerBound <= last.upperBound {
                result[result.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }

    /// The offset in the source of the shown character `index`; with `after`, of the place behind it (the end of a word
    /// is behind its last character, not where the next shown character starts, after the markup that may be between).
    func sourceOffset(ofShown index: Int, after: Bool = false) -> Int {
        Self.offset(in: pieces, ofShown: index, after: after)
    }

    private static func offset(in pieces: [Piece], ofShown index: Int, after: Bool = false) -> Int {
        var remaining = max(index, 0)
        for piece in pieces {
            let shownLength = piece.shown?.utf16.count ?? piece.length
            if remaining < shownLength {
                // inside what an entity stands for the place is the entity as a whole
                if piece.shown != nil { return after ? piece.source + piece.length : piece.source }
                return piece.source + remaining + (after ? 1 : 0)
            }
            remaining -= shownLength
        }
        return pieces.last.map { $0.source + $0.length } ?? 0
    }

    /// The words of the shown text, in order (what the page finds in the line as well, see `Web/test/fixtures`).
    var words: [String] {
        guard let expression = Self.words else { return [] }
        return expression.matches(in: text as String, range: NSRange(location: 0, length: text.length))
            .map { text.substring(with: $0.range) }
    }

    /// Where in the source the cursor goes for the `occurrence`-th word `word` of the shown text, `offset` characters
    /// into it; nil when there is no such word.
    func position(ofWord word: String, occurrence: Int, offset: Int) -> Int? {
        guard let words = Self.words else { return nil }
        let found = words.matches(in: text as String, range: NSRange(location: 0, length: text.length))
            .filter { text.substring(with: $0.range) == word }
        guard occurrence >= 0, occurrence < found.count else { return nil }
        let match = found[occurrence].range
        let inside = min(max(offset, 0), match.length)
        if inside == match.length { return sourceOffset(ofShown: match.location + inside - 1, after: true) }
        return sourceOffset(ofShown: match.location + inside)
    }
}
