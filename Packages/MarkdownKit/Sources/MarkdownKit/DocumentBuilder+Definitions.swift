import Foundation

/// Reference links in `MarkdownDocument.links` (#222). A reference `[text][label]` has no destination of its own:
/// the destination is written once in the definition `[label]: /url "title"`. So the model has one `Link` for
/// each definition (the first one of a label, as in CommonMark), not one for each use: the destination is where
/// a backlink points from and what a rename rewrites, and that place is in the definition, inside the span of
/// its `Link`. It is an image when the label is used by images only.
extension DocumentBuilder {
    mutating func addDefinitionLinks() {
        guard !definitionTokens.isEmpty else { return }
        let kinds = referenceKinds()
        var seen = Set<String>()
        var added: [Link] = []
        for token in definitionTokens {
            guard let definition = definitionParts(of: token), seen.insert(definition.key).inserted else { continue }
            let use = kinds[definition.key]
            var link = markdownLink(kind: use?.link == false ? .image : .markdown, parts: definition.parts)
            link.isUsedByImage = use?.image == true
            added.append(link)
        }
        guard !added.isEmpty else { return }
        // The links are in the order of the text.
        links = (links + added).enumerated().sorted {
            let (a, b) = ($0.element.location.range.lowerBound, $1.element.location.range.lowerBound)
            return a != b ? a < b : $0.offset < $1.offset
        }.map(\.element)
    }

    /// How each label is used: by an image (`![a][b]`), by a link, or both.
    private func referenceKinds() -> [String: (image: Bool, link: Bool)] {
        var kinds: [String: (image: Bool, link: Bool)] = [:]
        let multiline = multilineReferenceUses()
        let claimed = multiline.compactMap(\.claimed)
        for (position, token) in tokens.enumerated() {
            let isLink = token.kind == .linkReference
            guard isLink || token.kind == .imageReference, let key = referenceKey(at: position),
                !Self.isClaimed(token.range.lowerBound, by: claimed)
            else { continue }
            var use = kinds[key] ?? (image: false, link: false)
            if isLink { use.link = true } else { use.image = true }
            kinds[key] = use
        }
        for found in multiline {
            var use = kinds[found.key] ?? (image: false, link: false)
            if found.isImage { use.image = true } else { use.link = true }
            kinds[found.key] = use
        }
        return kinds
    }

    /// Whether `position` lies in one of `ranges`, which are in the order of the text and do not overlap: a binary
    /// search, so that a text full of such references is not read in quadratic time.
    static func isClaimed(_ position: Int, by ranges: [Range<Int>]) -> Bool {
        var low = 0
        var high = ranges.count
        while low < high {
            let middle = (low + high) / 2
            if ranges[middle].lowerBound <= position { low = middle + 1 } else { high = middle }
        }
        return low > 0 && ranges[low - 1].upperBound > position
    }

    /// The key of the label that the reference at `position` points to: the second label of `[text][label]`, else
    /// the text (`[text][]`, `[label]`).
    private func referenceKey(at position: Int) -> String? {
        let token = tokens[position]
        var label: Range<Int>?
        var text: Range<Int>?
        var next = position + 1
        while next < tokens.count, tokens[next].range.lowerBound < token.range.upperBound {
            let inner = tokens[next]
            if inner.kind == .linkTarget, inner.range.upperBound == token.range.upperBound - 1 { label = inner.range }
            if inner.kind == .linkText, text == nil { text = inner.range }
            next += 1
        }
        guard let range = label ?? text else { return nil }
        let decoded = DecodedLine(units[range.lowerBound..<min(range.upperBound, units.count)])
        return LinkReferences.key(decoded.scalars[...])
    }
}

/// The parts of a link as the scalars of its text and where they are (UTF-16): the parts of a definition may be
/// on different lines (up to three: `[label]:`, the destination, the title, see `DefinitionStage`).
struct LinkParts {
    /// From `[` to the end of the destination or the title.
    var location: Range<Int>
    var target: ArraySlice<Unicode.Scalar>
    var targetRange: Range<Int>?
    var title: ArraySlice<Unicode.Scalar>?
    var label: (text: ArraySlice<Unicode.Scalar>, range: Range<Int>)?
}

struct DefinitionParts {
    var key: String
    var parts: LinkParts
}

extension DocumentBuilder {
    /// The scalars of a line of a definition that follows the first one, from its first character that is not a
    /// space behind the markers of its containers, and the UTF-16 offset where they start. Nil for another line.
    private func partLine(_ line: Int) -> (decoded: DecodedLine, origin: Int)? {
        guard line < infos.count, infos[line].kind == .definitionPart else { return nil }
        var lower = max(markerEnd[line], index.starts[line])
        let end = index.contentEnds[line]
        while lower < end, units[lower] == 0x20 || units[lower] == 0x09 { lower += 1 }
        return (DecodedLine(units[lower..<end]), lower)
    }

    /// The title that is alone on the line after the one at `line` (a definition that has none yet).
    private func titleLine(after line: Int) -> (text: ArraySlice<Unicode.Scalar>, end: Int)? {
        guard let part = partLine(line + 1), let title = LinkReferences.titleLine(part.decoded.scalars, from: 0) else {
            return nil
        }
        return (part.decoded.scalars[title.title], part.origin + part.decoded.offsets[title.end])
    }

    func definitionParts(of token: Token) -> DefinitionParts? {
        let base = token.range.lowerBound
        let line = index.line(at: base)
        let decoded = DecodedLine(units[base..<min(index.contentEnds[line], units.count)])
        let s = decoded.scalars
        func absolute(_ range: Range<Int>) -> Range<Int> {
            (base + decoded.offsets[range.lowerBound])..<(base + decoded.offsets[range.upperBound])
        }
        // `[^note]: text` is a footnote and is read first, as the line scanner does.
        guard LinkReferences.footnoteDefinition(s, from: 0) == nil else { return nil }
        if let definition = LinkReferences.definition(s, from: 0) {
            var title = definition.title.map { s[$0] }
            var end = base + decoded.offsets[definition.end]
            if title == nil, let next = titleLine(after: line) { (title, end) = (next.text, next.end) }
            return DefinitionParts(
                key: definition.key,
                parts: LinkParts(
                    location: base..<end, target: s[definition.destination],
                    targetRange: definition.destination.isEmpty ? nil : absolute(definition.destination), title: title,
                    label: (s[definition.label], absolute(definition.label))))
        }
        // `[label]:` and the destination (and the title) on the lines after it.
        guard let opening = LinkReferences.definitionOpening(s, from: 0), let part = partLine(line + 1),
            let destination = LinkReferences.destinationLine(part.decoded.scalars, from: 0)
        else { return nil }
        let text = part.decoded.scalars
        func absolutePart(_ range: Range<Int>) -> Range<Int> {
            (part.origin + part.decoded.offsets[range.lowerBound])..<(part.origin
                + part.decoded.offsets[range.upperBound])
        }
        var title = destination.title.map { text[$0] }
        var end = part.origin + part.decoded.offsets[destination.end]
        if title == nil, let next = titleLine(after: line + 1) { (title, end) = (next.text, next.end) }
        return DefinitionParts(
            key: opening.key,
            parts: LinkParts(
                location: base..<end, target: text[destination.destination],
                targetRange: destination.destination.isEmpty ? nil : absolutePart(destination.destination),
                title: title, label: (s[opening.label], absolute(opening.label))))
    }
}
