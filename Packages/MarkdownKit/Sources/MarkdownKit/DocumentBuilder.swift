import Foundation

/// A token with the line it is on.
private struct LineToken {
    var line: Int
    var token: Token
}

/// Walks the tokens once and builds the lists of the model; the elements that span lines (callouts, comments,
/// code blocks) are put together from what the tokenizer recorded for each line.
struct DocumentBuilder {
    let tokens: [Token]
    let units: [UInt16]
    let index: LineIndex
    let infos: [MarkdownTokenizer.LineInfo]

    var frontmatter: Frontmatter?
    var headings: [Heading] = []
    var links: [Link] = []
    var tags: [Tag] = []
    var blockIDs: [BlockID] = []
    var callouts: [Callout] = []
    var comments: [HiddenComment] = []
    var codeBlocks: [CodeBlock] = []
    var mathBlocks: [MathBlock] = []
    var taskLines: [TaskLine] = []

    /// UTF-16 offset of the code of a line of a fenced block (after the markers of its containers), or -1.
    private var codeStart: [Int]
    private var firstQuote: [Int]
    /// UTF-16 offset after the last quote or list marker of each line, or -1.
    var markerEnd: [Int]

    init(tokenizer: MarkdownTokenizer) {
        tokens = tokenizer.tokens
        units = tokenizer.codeUnits
        infos = tokenizer.lineInfos
        var lineIndex = LineIndex(length: units.count)
        for info in infos {
            lineIndex.starts.append(info.start)
            lineIndex.contentEnds.append(info.start + info.contentLength)
        }
        index = lineIndex
        codeStart = [Int](repeating: -1, count: infos.count)
        firstQuote = [Int](repeating: -1, count: infos.count)
        markerEnd = [Int](repeating: -1, count: infos.count)
    }

    private var delimiters: [Int] = []
    private var calloutMarkers: [LineToken] = []
    private var fences: [LineToken] = []
    private var languages: [Int: Range<Int>] = [:]
    private var mathLines: [LineToken] = []
    private var commentTokens: [LineToken] = []
    private var blockIDTokens: [LineToken] = []
    var definitionTokens: [Token] = []

    mutating func build() {
        for (position, token) in tokens.enumerated() {
            let line = index.line(at: token.range.lowerBound)
            switch token.kind {
            case .wikilink, .embed, .link, .image:
                if let link = makeLink(at: position) { links.append(link) }
            case .tag: addTag(token)
            default: visitBlockToken(token, line: line)
            }
        }
        addFrontmatter(delimiters: delimiters)
        addBlockIDs(blockIDTokens)
        addCallouts(calloutMarkers)
        addComments(commentTokens)
        addCodeBlocks()
        addMathBlocks(mathLines)
        addDefinitionLinks()
    }

    /// Records what a token of the block structure says about its line; the elements that span lines are built
    /// from these records afterwards.
    private mutating func visitBlockToken(_ token: Token, line: Int) {
        switch token.kind {
        case .heading(let level): addHeading(level: level, token: token, line: line)
        case .codeBlock:
            codeStart[line] = token.range.lowerBound
        case .mathBlock: mathLines.append(LineToken(line: line, token: token))
        case .codeFence: fences.append(LineToken(line: line, token: token))
        case .codeLanguage: languages[line] = token.range
        case .quoteMarker:
            if firstQuote[line] < 0 { firstQuote[line] = token.range.lowerBound }
            markerEnd[line] = max(markerEnd[line], token.range.upperBound)
        case .listMarker:
            markerEnd[line] = max(markerEnd[line], token.range.upperBound)
        case .calloutMarker: calloutMarkers.append(LineToken(line: line, token: token))
        case .blockID: blockIDTokens.append(LineToken(line: line, token: token))
        case .comment where infos[line].kind != .htmlComment:
            commentTokens.append(LineToken(line: line, token: token))
        case .taskCheckbox(let state):
            taskLines.append(
                TaskLine(state: state, location: index.location(lineContent(line)), checkboxRange: token.range))
        case .frontmatterDelimiter: delimiters.append(line)
        case .linkDefinition: definitionTokens.append(token)
        default: break
        }
    }

    // MARK: Text helpers

    private func lineContent(_ line: Int) -> Range<Int> { index.starts[line]..<index.contentEnds[line] }

    private func string(_ range: Range<Int>) -> String {
        String(decoding: units[min(range.lowerBound, units.count)..<min(range.upperBound, units.count)], as: UTF16.self)
    }

    private func trimmed(_ range: Range<Int>) -> Range<Int> {
        var lower = range.lowerBound
        var upper = range.upperBound
        while lower < upper, units[lower] == 0x20 || units[lower] == 0x09 { lower += 1 }
        while upper > lower, units[upper - 1] == 0x20 || units[upper - 1] == 0x09 { upper -= 1 }
        return lower..<upper
    }

    // MARK: Headings, tags

    private mutating func addHeading(level: Int, token: Token, line: Int) {
        var lower = token.range.lowerBound
        let end = index.contentEnds[line]
        if infos[line].kind == .setextHeading {
            // The text of a setext heading is the whole paragraph above the underline (its lines joined by a space,
            // as the preview shows it); the heading starts on the first line of the paragraph.
            let first = blockStart(of: line)
            let pieces = (first...line).map { trimmed(max(markerEnd[$0], index.starts[$0])..<index.contentEnds[$0]) }
            let text = pieces[0].lowerBound..<(pieces.last?.upperBound ?? end)
            headings.append(
                Heading(
                    level: level, text: pieces.map { string($0) }.joined(separator: " "),
                    location: index.location(index.starts[first]..<end), textRange: text))
            return
        }
        while lower < end, units[lower] == 0x20 || units[lower] == 0x09 { lower += 1 }
        lower = min(lower + level, end)
        var upper = trimmed(lower..<end).upperBound
        lower = trimmed(lower..<end).lowerBound
        // The closing sequence: `#`s preceded by a space (or the whole text), `## Title ##`.
        var hashes = upper
        while hashes > lower, units[hashes - 1] == 0x23 { hashes -= 1 }
        if hashes < upper, hashes == lower || units[hashes - 1] == 0x20 || units[hashes - 1] == 0x09 {
            upper = trimmed(lower..<hashes).upperBound
        }
        let text = lower..<max(lower, upper)
        headings.append(
            Heading(level: level, text: string(text), location: index.location(lineContent(line)), textRange: text))
    }

    private mutating func addTag(_ token: Token) {
        let name = string((token.range.lowerBound + 1)..<token.range.upperBound)
        tags.append(Tag(name: name.precomposedStringWithCanonicalMapping, location: index.location(token.range)))
    }

    // MARK: Frontmatter

    private mutating func addFrontmatter(delimiters: [Int]) {
        guard delimiters.count >= 2, delimiters[0] == 0 else { return }
        let closing = delimiters[1]
        let yamlLines = Array(1..<closing)
        // Every line keeps its terminator (as `\n`), also the last one: `|+` keeps trailing line breaks.
        let yaml = yamlLines.map { string(lineContent($0)) + "\n" }.joined()
        var result = Frontmatter(
            location: index.location(0..<index.end(of: closing)), yaml: yaml, yamlStartLine: 1, entries: [],
            error: nil)
        do {
            result.entries = try FrontmatterParser.parse(yaml).map {
                FrontmatterEntry(
                    key: $0.key, value: $0.value, line: documentLine(yamlLine: $0.line, closing: closing),
                    scalarStyle: $0.scalarStyle)
            }
        } catch let failure as FrontmatterParser.Failure {
            result.error = error(failure, closing: closing)
        } catch {
            result.error = FrontmatterError(message: "The frontmatter is not valid YAML", line: 1, column: 0, offset: 0)
        }
        frontmatter = result
    }

    /// The 1-based line of the YAML text as a line of the note (the YAML starts on line 1); at most the closing
    /// delimiter.
    private func documentLine(yamlLine: Int, closing: Int) -> Int {
        min(max(yamlLine, 1), closing)
    }

    private func error(_ failure: FrontmatterParser.Failure, closing: Int) -> FrontmatterError {
        let line = min(documentLine(yamlLine: failure.line, closing: closing), max(index.count - 1, 0))
        // libyaml counts columns in scalars, the model in UTF-16 code units.
        let decoded = DecodedLine(units[index.starts[line]..<index.contentEnds[line]])
        let column = decoded.offsets[min(max(failure.column - 1, 0), decoded.scalars.count)]
        return FrontmatterError(
            message: failure.message, line: line, column: column, offset: index.starts[line] + column)
    }

    // MARK: Block IDs

    private mutating func addBlockIDs(_ found: [LineToken]) {
        for (line, token) in found.map({ ($0.line, $0.token) }) {
            let id = string((token.range.lowerBound + 1)..<token.range.upperBound)
            blockIDs.append(
                BlockID(id: id, location: index.location(token.range), blockLines: blockStart(of: line)...line))
        }
    }

    /// The first line of the paragraph or list item that ends on `line`: the tokenizer knows which lines continue
    /// the paragraph of the line before (same containers, no new one), so a line outside the container of the
    /// line before (`- a` then `b`) starts its own block.
    private func blockStart(of line: Int) -> Int {
        var start = line
        while start > 0, infos[start].continuesParagraph, infos[start - 1].kind == .text { start -= 1 }
        return start
    }

    // MARK: Callouts

    private mutating func addCallouts(_ markers: [LineToken]) {
        for (line, token) in markers.map({ ($0.line, $0.token) }) {
            // `[!name]`, the attributes `{.red.home}` and an optional `+` or `-`.
            let marker = Array(string(token.range).unicodeScalars)
            guard let close = marker.firstIndex(of: "]"), close >= 2 else { continue }
            let type = CalloutVocabulary.trimmed(String(String.UnicodeScalarView(marker[2..<close])))
            var next = close + 1
            var attributes: Callout.Attributes?
            if next < marker.count, marker[next] == "{", let end = marker[next...].firstIndex(of: "}") {
                attributes = Callout.Attributes(String(String.UnicodeScalarView(marker[(next + 1)..<end])))
                next = end + 1
            }
            let sign = next < marker.count ? marker[next] : nil
            let fold: Callout.Fold = sign == "+" ? .expanded : sign == "-" ? .collapsed : .notFoldable
            let (canonical, isKnown) = Callout.resolve(type)
            let (color, icon) = Callout.style(canonical: canonical, isKnown: isKnown, attributes: attributes)
            var last = line
            while continuesCallout(last + 1, depth: infos[line].stackDepth) { last += 1 }
            let titleRange = trimmed(token.range.upperBound..<index.contentEnds[line])
            let start = firstQuote[line] >= 0 ? firstQuote[line] : token.range.lowerBound
            callouts.append(
                Callout(
                    type: type, canonicalType: canonical, isKnownType: isKnown, color: color, icon: icon,
                    hasAttributes: attributes != nil, fold: fold,
                    title: string(titleRange),
                    location: index.location(start..<max(index.contentEnds[last], start))))
        }
    }

    /// The line continues all `depth` containers that are open after the first line of the callout (the last of
    /// them is the callout's quote), so it ends with its quote, its list item or an outer container.
    private func continuesCallout(_ line: Int, depth: Int) -> Bool {
        line < index.count && infos[line].matched >= depth
    }

    // MARK: Comments

    /// The `%%` tokens are one per line; a line that starts inside a comment continues the one before.
    private mutating func addComments(_ found: [LineToken]) {
        var open: Range<Int>?
        var previousLine = -1
        for (line, token) in found.map({ ($0.line, $0.token) }) {
            if let current = open, infos[line].commentAtStart, line != previousLine {
                open = current.lowerBound..<token.range.upperBound
            } else {
                if let finished = open { appendComment(finished) }
                open = token.range
            }
            previousLine = line
        }
        if let finished = open { appendComment(finished) }
    }

    private mutating func appendComment(_ range: Range<Int>) {
        let inner =
            range.count >= 4 ? (range.lowerBound + 2)..<(range.upperBound - 2) : range.lowerBound..<range.lowerBound
        let text = string(inner).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        comments.append(HiddenComment(location: index.location(range), text: text))
    }

    // MARK: Math blocks

    /// The lines with a `mathBlock` token: a line that the tokenizer scanned inside a block continues it.
    private mutating func addMathBlocks(_ found: [LineToken]) {
        var first = 0
        while first < found.count {
            var last = first
            while last + 1 < found.count {
                let next = found[last + 1].line
                guard infos[next].insideMath, next == found[last].line + 1 else { break }
                last += 1
            }
            let lines = found[first...last].map { (line: $0.line, start: $0.token.range.lowerBound) }
            let content = lines.map { string($0.start..<index.contentEnds[$0.line]) }
            let begin = found[first].token.range.lowerBound
            let end = index.contentEnds[found[last].line]
            // The block is closed when its last line has a `$$` (the first line has one more only on one line).
            let closed = Self.closesMath(content, singleLine: first == last)
            mathBlocks.append(
                MathBlock(
                    location: index.location(begin..<max(end, begin)), content: content.joined(separator: "\n"),
                    isClosed: closed))
            first = last + 1
        }
    }

    private static func closesMath(_ content: [String], singleLine: Bool) -> Bool {
        guard let last = content.last else { return false }
        let text = singleLine ? String(last.drop { $0 == " " || $0 == "\t" }.dropFirst(2)) : last
        return text.contains("$$")
    }

    // MARK: Code blocks

    private mutating func addCodeBlocks() {
        var consumed = -1
        var fenceAt: [Int: Token] = [:]
        for found in fences { fenceAt[found.line] = found.token }
        for (line, fence) in fences.map({ ($0.line, $0.token) }) where line > consumed && !infos[line].insideFence {
            var last = line
            var closing: Token?
            var next = line + 1
            while next < index.count, infos[next].insideFence {
                last = next
                if let close = fenceAt[next] {
                    closing = close
                    break
                }
                next += 1
            }
            consumed = last
            let infoRange = trimmed(fence.range.upperBound..<index.contentEnds[line])
            let language = languages[line].map { string($0) }
            let contentLines = closing == nil ? (line + 1)..<(last + 1) : (line + 1)..<last
            var content: [String] = []
            for contentLine in contentLines {
                let lower = codeStart[contentLine]
                let end = index.contentEnds[contentLine]
                content.append(lower >= 0 && lower <= end ? string(lower..<end) : "")
            }
            let contentRange: Range<Int>? =
                contentLines.isEmpty
                ? nil : index.starts[contentLines.lowerBound]..<index.contentEnds[contentLines.upperBound - 1]
            let upper = closing?.range.upperBound ?? index.contentEnds[last]
            codeBlocks.append(
                CodeBlock(
                    kind: Self.codeKind(language), language: language, info: string(infoRange),
                    location: index.location(fence.range.lowerBound..<max(upper, fence.range.upperBound)),
                    content: content.joined(separator: "\n"), contentRange: contentRange,
                    isClosed: closing != nil))
        }
    }

    private static func codeKind(_ language: String?) -> CodeBlock.Kind {
        switch language?.lowercased() {
        case "tasks": .tasks
        case "view": .view
        case "mermaid": .mermaid
        case "plantuml": .plantuml
        case "dot", "graphviz": .graphviz
        case "markmap": .markmap
        default: .other
        }
    }

    // MARK: Links

    /// The link that starts with the token at `position`. A wikilink gets its target and text from the tokens
    /// inside it, a Markdown link is read again from its own text.
    private func makeLink(at position: Int) -> Link? {
        let token = tokens[position]
        guard token.kind == .wikilink || token.kind == .embed else { return makeMarkdownLink(token) }
        var target: Range<Int>?
        var text: Range<Int>?
        var next = position + 1
        while next < tokens.count, tokens[next].range.lowerBound < token.range.upperBound {
            if tokens[next].kind == .linkTarget, target == nil { target = tokens[next].range }
            if tokens[next].kind == .linkText, text == nil { text = tokens[next].range }
            next += 1
        }
        return makeWikilink(token, target: target, text: text)
    }

    private func makeWikilink(_ token: Token, target: Range<Int>?, text: Range<Int>?) -> Link {
        let isEmbed = token.kind == .embed
        let raw = target.map(string) ?? ""
        var note = raw
        var fragment = LinkParsing.Fragment()
        if let hash = raw.firstIndex(of: "#") {
            note = String(raw[..<hash])
            let kind = Link.kind(ofTarget: note.trimmingCharacters(in: .whitespaces))
            fragment = LinkParsing.fragment(String(raw[raw.index(after: hash)...]), allowPage: kind == .pdf)
        }
        // A size is only for what has one: an image or a PDF; after a note `|300` is its text.
        let kind = Link.kind(ofTarget: note.trimmingCharacters(in: .whitespaces))
        let alias = LinkParsing.aliasAndSize(
            text.map(string) ?? "", isEmbed: isEmbed && (kind == .image || kind == .pdf))
        return Link(
            kind: isEmbed ? .embed : .wikilink, location: index.location(token.range),
            target: note.trimmingCharacters(in: .whitespaces), heading: fragment.heading, blockID: fragment.blockID,
            page: fragment.page, text: alias.text, title: nil, width: alias.width, height: alias.height,
            isExternal: false, targetRange: target, textRange: text)
    }

    private func makeMarkdownLink(_ token: Token) -> Link? {
        let isImage = token.kind == .image
        let decoded = DecodedLine(units[token.range])
        let s = decoded.scalars
        let open = isImage ? 1 : 0
        guard open < s.count, s[open] == "[",
            let close = labelEnd(s, open, s.count, CodeSpans(s), LineMemo()), close + 1 < s.count, s[close + 1] == "(",
            let destination = linkDestination(s, close + 1, s.count)
        else { return nil }
        return markdownLink(
            kind: isImage ? .image : .markdown, location: token.range, line: decoded, destination: destination,
            label: open + 1..<close)
    }

    /// A Markdown link or image (`[label](destination "title")`) or a reference definition
    /// (`[label]: destination "title"`) from the scalars of its line, which starts where `location` does: the
    /// destination is read the same way.
    func markdownLink(
        kind: Link.Kind, location: Range<Int>, line decoded: DecodedLine, destination: LinkDestination,
        label labelRange: Range<Int>
    ) -> Link {
        let s = decoded.scalars
        func absolute(_ range: Range<Int>) -> Range<Int> {
            (location.lowerBound + decoded.offsets[range.lowerBound])..<(location.lowerBound
                + decoded.offsets[range.upperBound])
        }
        return markdownLink(
            kind: kind,
            parts: LinkParts(
                location: location, target: s[destination.target],
                targetRange: destination.target.isEmpty ? nil : absolute(destination.target),
                title: destination.title.map { s[$0] },
                label: labelRange.isEmpty ? nil : (s[labelRange], absolute(labelRange))))
    }

    /// The same from the parts, which may be on different lines (a definition): the destination and the title
    /// as scalars, the destination and the label with their UTF-16 ranges in the text.
    func markdownLink(kind: Link.Kind, parts: LinkParts) -> Link {
        let raw = LinkParsing.unescape(parts.target)
        let external = LinkParsing.isExternal(raw)
        var path = raw
        var fragment = LinkParsing.Fragment()
        if !external {
            let parts = LinkParsing.split(destination: raw)
            path = parts.path
            fragment =
                parts.fragment.map { LinkParsing.fragment($0, allowPage: Link.kind(ofTarget: path) == .pdf) }
                ?? LinkParsing.Fragment()
        }
        return Link(
            kind: kind, location: index.location(parts.location), target: path,
            heading: fragment.heading, blockID: fragment.blockID, page: fragment.page,
            text: parts.label.map { String(String.UnicodeScalarView($0.text)) },
            title: parts.title.map { LinkParsing.unescape($0) }, width: nil, height: nil,
            isExternal: external, targetRange: parts.targetRange, textRange: parts.label?.range)
    }
}
