// swiftlint:disable identifier_name
// Index arithmetic over scalar arrays reads best with short names.

import Foundation

/// Where a reference `[text][label]` points to: the key of the label, the end of the reference and the range of
/// the second label (nil for `[text][]` and `[text]`).
struct ReferenceTarget {
    var key: String
    var end: Int
    var label: Range<Int>?
}

/// Reference links, footnotes and bare links (GFM extended autolinks) of the inline scanner.
extension InlineScanner {
    // MARK: Reference links

    /// `[text][label]`, `[label][]` or `[label]` (and the image forms with `!`) whose label is defined, with the
    /// `[` at `open` and its `]` at `close`; a footnote `[^name]` whose note is defined. Returns the index after it.
    mutating func referenceLink(open: Int, close: Int, bang: Int?, _ hi: Int) -> Int? {
        guard let target = referenceTarget(open: open, close: close, hi) else { return nil }
        // Links cannot contain links: when the text holds one, the outer brackets are plain text.
        guard references.contains(target.key), bang != nil || !containsLink(open + 1, close) else { return nil }
        let start = bang ?? open
        add(bang == nil ? .linkReference : .imageReference, start, target.end)
        if close > open + 1 {
            add(.linkText, open + 1, close)
            if bang == nil { scanSpan(open + 1, close, links: false) }
        }
        if let label = target.label { add(.linkTarget, label.lowerBound, label.upperBound) }
        protect(start, target.end)
        return target.end
    }

    /// A footnote reference `[^name]` at `open` whose note is defined. The name is read as the preview does (up to
    /// the first `]`, even when it has a bracket or a backslash in it). Returns the index after it.
    mutating func footnoteReference(at open: Int, _ hi: Int) -> Int? {
        guard open + 1 < hi, s[open + 1] == "^", let close = LinkReferences.footnoteEnd(s, open, hi) else { return nil }
        let key = LinkReferences.footnoteKey(s[(open + 2)..<close])
        memo.queried.append(key)
        guard references.contains(key) else { return nil }
        add(.footnoteReference, open, close + 1)
        protect(open, close + 1)
        return close + 1
    }

    /// The key of the label a reference at `open`...`close` points to, where the reference ends and the range of
    /// the second label of `[text][label]`. Nil when it cannot be a reference (the text has brackets and no label
    /// follows, or the label is blank).
    func referenceTarget(open: Int, close: Int, _ hi: Int) -> ReferenceTarget? {
        let textIsLabel = LinkReferences.labelEnd(s, open, hi) == close
        var key: String?
        var end = close + 1
        var label: Range<Int>?
        if close + 2 < hi, s[close + 1] == "[", s[close + 2] == "]" {
            // `[text][]`
            end = close + 3
            if textIsLabel { key = LinkReferences.key(s[(open + 1)..<close]) }
        } else if close + 1 < hi, s[close + 1] == "[", let close2 = LinkReferences.labelEnd(s, close + 1, hi) {
            end = close2 + 1
            label = (close + 2)..<close2
            key = LinkReferences.key(s[close + 2..<close2])
        } else if textIsLabel {
            key = LinkReferences.key(s[(open + 1)..<close])
        }
        guard let key, !key.isEmpty else { return nil }
        memo.queried.append(key)
        if textIsLabel { memo.queried.append(LinkReferences.key(s[(open + 1)..<close])) }
        return ReferenceTarget(key: key, end: end, label: label)
    }

    /// Whether `s[lo..<hi]` holds a link of its own (an inline link or a reference that is defined).
    func containsLink(_ lo: Int, _ hi: Int) -> Bool {
        var i = lo
        while i < hi {
            switch s[i] {
            case "\\":
                i += 2
            case "`":
                i = spans.end(s, at: i, hi) ?? i + runLength(s, i, hi)
            case "!":
                i += i + 1 < hi && s[i + 1] == "[" ? 2 : 1
            case "[":
                if i + 1 < hi, s[i + 1] == "[" {
                    i += 2
                    continue
                }
                guard let close = labelEnd(s, i, hi, spans, memo) else {
                    i += 1
                    continue
                }
                if close + 1 < hi, s[close + 1] == "(", linkDestination(s, close + 1, hi) != nil { return true }
                if let target = referenceTarget(open: i, close: close, hi), references.contains(target.key) {
                    return true
                }
                i += 1
            default:
                i += 1
            }
        }
        return false
    }

    // MARK: Bare links

    /// End of a bare link at `i` (GFM extended autolinks): `https://...`, `www....`, `mailto:` and `xmpp:`
    /// addresses, and plain e-mail addresses.
    func bareLinkEnd(at i: Int, lo: Int, _ hi: Int) -> Int? {
        let c = s[i]
        let isLetter = isASCIILetter(c)
        guard isLetter || isASCIIDigit(c) else { return nil }
        let before: Unicode.Scalar? = i > lo ? s[i - 1] : nil
        let startsWord = before.map { !(isASCIILetter($0) || isASCIIDigit($0)) } ?? true
        let mayStartAddress = isLetter && (hasColon || c == "w" || c == "W") && startsWord
        if mayStartAddress, let end = urlEnd(at: i, hi) ?? prefixedAddressEnd(at: i, hi) { return end }
        if hasAt, before.map({ !isBareEmailScalar($0) }) ?? true { return emailEnd(s, i, hi, strictDomain: false) }
        return nil
    }

    static let addressPrefixes: [(scalars: Scalars, allowsPath: Bool)] = [
        (Array("mailto:".unicodeScalars), false), (Array("xmpp:".unicodeScalars), true),
    ]

    /// `mailto:foo@bar.baz`, `xmpp:foo@bar.baz/path`.
    func prefixedAddressEnd(at i: Int, _ hi: Int) -> Int? {
        guard hasAt else { return nil }
        let first = lowerASCII(s[i])
        guard first == "m" || first == "x" else { return nil }
        for (scalars, allowsPath) in Self.addressPrefixes {
            guard i + scalars.count < hi, (0..<scalars.count).allSatisfy({ lowerASCII(s[i + $0]) == scalars[$0] }),
                var end = emailEnd(s, i + scalars.count, hi, strictDomain: false)
            else { continue }
            if allowsPath, end < hi, s[end] == "/" {
                var path = end + 1
                while path < hi {
                    let c = s[path]
                    guard isASCIILetter(c) || isASCIIDigit(c) || "@._-".unicodeScalars.contains(c) else { break }
                    path += 1
                }
                while path > end + 1, s[path - 1] == "." { path -= 1 }
                end = path
            }
            return end
        }
        return nil
    }
}

// swiftlint:enable identifier_name
