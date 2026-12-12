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
            let end = index.contentEnds[index.line(at: token.range.lowerBound)]
            let decoded = DecodedLine(units[token.range.lowerBound..<min(end, units.count)])
            let s = decoded.scalars
            // `[^note]: text` is a footnote and is read first, as the line scanner does.
            guard LinkReferences.footnoteDefinition(s, from: 0) == nil,
                let definition = LinkReferences.definition(s, from: 0), seen.insert(definition.key).inserted
            else { continue }
            let destination = LinkDestination(
                target: definition.destination, title: definition.title, end: definition.end)
            let base = token.range.lowerBound
            added.append(
                markdownLink(
                    kind: kinds[definition.key] == .image ? .image : .markdown,
                    location: base..<(base + decoded.offsets[definition.end]), line: decoded, destination: destination,
                    label: definition.label))
        }
        guard !added.isEmpty else { return }
        // The links are in the order of the text.
        links = (links + added).enumerated().sorted {
            let (a, b) = ($0.element.location.range.lowerBound, $1.element.location.range.lowerBound)
            return a != b ? a < b : $0.offset < $1.offset
        }.map(\.element)
    }

    /// How each label is used: `.image` when only images (`![a][b]`) use it, `.markdown` when a link does.
    private func referenceKinds() -> [String: Link.Kind] {
        var kinds: [String: Link.Kind] = [:]
        for (position, token) in tokens.enumerated() {
            let isLink = token.kind == .linkReference
            guard isLink || token.kind == .imageReference, let key = referenceKey(at: position) else { continue }
            if isLink || kinds[key] == nil { kinds[key] = isLink ? .markdown : .image }
        }
        return kinds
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
