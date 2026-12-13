// swiftlint:disable identifier_name
// Index arithmetic over scalar arrays reads best with short names.

import Foundation

/// Reference links in the text of a task (`[text][label]`, `[label][]`, `[label]`, and the image forms) are links
/// like `[text](url)`: a date or a tag inside is no token. The editor (`MarkdownKit`, `LinkReferences`) decides
/// that a reference is a link when its label is defined somewhere in the note; this is the same decision for
/// the task parser, which does not depend on `MarkdownKit` (it also runs in extensions and on Linux). The
/// parity with the editor is tested in `IndexKit` (`TaskParityTests`).
typealias ReferenceLabels = Set<String>

/// The labels a task line is read with. Not part of the identity of the task (two tasks with the same line are
/// equal), it is only carried along so that an edit of the line reads it as the whole note did.
struct ReferenceContext: Sendable, Hashable {
    var labels: ReferenceLabels = []
    static func == (lhs: ReferenceContext, rhs: ReferenceContext) -> Bool { true }
    func hash(into hasher: inout Hasher) {}
}

/// The key of a link label: case folded, runs of white space turned into one space, trimmed, no Unicode
/// normalization (the same as `LinkReferences.key`).
func referenceKey(_ label: ArraySlice<Unicode.Scalar>) -> String {
    var scalars = String.UnicodeScalarView()
    var pendingSpace = false
    for c in label {
        if isUnicodeWhitespace(c) {
            pendingSpace = !scalars.isEmpty
        } else {
            if pendingSpace { scalars.append(" ") }
            pendingSpace = false
            scalars.append(c)
        }
    }
    let text = String(scalars).uppercased().lowercased().replacingOccurrences(of: "ß", with: "ss")
    // The UTF-8 bytes as scalars: Swift compares strings by canonical equivalence, the preview by code points.
    return String(String.UnicodeScalarView(text.utf8.map { Unicode.Scalar($0) }))
}

private func isUnicodeWhitespace(_ c: Unicode.Scalar) -> Bool {
    c.value < 128 ? (c == " " || (c.value >= 9 && c.value <= 13)) : c.properties.isWhitespace
}

private func isASCIIPunctuation(_ c: Unicode.Scalar) -> Bool {
    (c.value >= 33 && c.value <= 47) || (c.value >= 58 && c.value <= 64) || (c.value >= 91 && c.value <= 96)
        || (c.value >= 123 && c.value <= 126)
}

/// The `]` that closes the label that starts with the `[` at `open`: at most 999 characters, no unescaped
/// brackets inside, not only white space.
func referenceLabelEnd(_ s: Scalars, _ open: Int, _ hi: Int) -> Int? {
    guard open < hi, s[open] == "[" else { return nil }
    var i = open + 1
    var hasContent = false
    while i < hi {
        switch s[i] {
        case "\\":
            hasContent = true
            i += i + 1 < hi && isASCIIPunctuation(s[i + 1]) ? 2 : 1
            continue
        case "[": return nil
        case "]": return hasContent && i - open <= 1000 ? i : nil
        default: if !isUnicodeWhitespace(s[i]) { hasContent = true }
        }
        i += 1
    }
    return nil
}

/// The link whose definition `[label]: destination "title"` fills the line `s[from...]`: its key, and whether the
/// definition is complete without a title, so the next line may be one. Nil when it is no definition. Not a
/// definition: a footnote `[^name]:`, a line with a `%%` (it may open a comment), a destination that is a
/// `[[wikilink]]` or an embed, and `[x]:` and the like at the start of a list item (a task state).
func referenceDefinitionKey(_ s: Scalars, from: Int, startsItem: Bool) -> (key: String, hasTitle: Bool)? {
    guard let close = definitionLabelEnd(s, from: from, startsItem: startsItem) else { return nil }
    var j = close + 2
    while j < s.count, isSpace(s[j]) { j += 1 }
    guard let target = referenceDestinationLine(s, from: j), !isWikiDestination(s, target.range),
        commentMarkers(s).isEmpty
    else { return nil }
    return (referenceKey(s[(from + 1)..<close]), target.hasTitle)
}

/// The key of the link whose definition `[label]:` is all that its line has: the destination is on the next line.
func referenceDefinitionOpeningKey(_ s: Scalars, from: Int, startsItem: Bool) -> String? {
    guard let close = definitionLabelEnd(s, from: from, startsItem: startsItem),
        s[(close + 2)...].allSatisfy(isSpace), commentMarkers(s).isEmpty
    else { return nil }
    return referenceKey(s[(from + 1)..<close])
}

/// The `]` of `[label]:` at `from`, nil when it is a footnote, or the label is a task state in a list item.
private func definitionLabelEnd(_ s: Scalars, from: Int, startsItem: Bool) -> Int? {
    guard from < s.count, s[from] == "[", let close = referenceLabelEnd(s, from, s.count), close + 1 < s.count,
        s[close + 1] == ":", !isFootnoteDefinition(s, from)
    else { return nil }
    if startsItem, close - from == 2, " @xX-".unicodeScalars.contains(s[from + 1]) { return nil }
    return close
}

/// A destination `[[Note]]` or `![[image.png]]`: Note62 syntax, not the destination of a definition.
func isWikiDestination(_ s: Scalars, _ range: Range<Int>) -> Bool {
    if range.count >= 4, s[range.lowerBound] == "[", s[range.lowerBound + 1] == "[" { return true }
    return range.count >= 5 && s[range.lowerBound] == "!" && s[range.lowerBound + 1] == "["
        && s[range.lowerBound + 2] == "["
}

/// A destination at `from` and then only white space or a title: the range of the destination and whether there
/// is a title.
func referenceDestinationLine(_ s: Scalars, from: Int) -> (range: Range<Int>, hasTitle: Bool)? {
    guard let target = destination(s, from: from), hasOnlyATitleAfter(s, target.end) else { return nil }
    var end = target.end
    while end < s.count, isSpace(s[end]) { end += 1 }
    return (target.range, end < s.count)
}

/// A title (`"..."`, `'...'`, `(...)`) at `from` and only white space after it.
func isReferenceTitleLine(_ s: Scalars, from: Int) -> Bool {
    guard from < s.count, s[from] == "\"" || s[from] == "'" || s[from] == "(" else { return false }
    return closesTitle(s, from)
}

/// `[^name]:` as the preview reads it: the name is anything up to the first `]` that has no space in it.
func isFootnoteDefinition(_ s: Scalars, _ open: Int) -> Bool {
    guard open + 2 < s.count, s[open + 1] == "^", let close = footnoteEnd(s, open, s.count) else { return false }
    return close + 1 < s.count && s[close + 1] == ":"
}

private func footnoteEnd(_ s: Scalars, _ open: Int, _ hi: Int) -> Int? {
    guard open + 2 < hi, s[open] == "[", s[open + 1] == "^" else { return nil }
    var i = open + 2
    while i < hi {
        if s[i] == "]" { return i > open + 2 ? i : nil }
        if s[i] == " " { return nil }
        i += 1
    }
    return nil
}

private func destination(_ s: Scalars, from start: Int) -> (range: Range<Int>, end: Int)? {
    guard start < s.count else { return nil }
    if s[start] == "<" {
        var j = start + 1
        while j < s.count, s[j] != ">" {
            if s[j] == "<" { return nil }
            j += s[j] == "\\" ? 2 : 1
        }
        return j < s.count ? (start + 1..<j, j + 1) : nil
    }
    var j = start
    var depth = 0
    while j < s.count, s[j].value > 32, s[j].value != 127 {
        if s[j] == "\\" {
            j += 2
            continue
        }
        if s[j] == "(" {
            depth += 1
        } else if s[j] == ")" {
            if depth == 0 { break }
            depth -= 1
        }
        j += 1
    }
    let end = min(j, s.count)
    return depth == 0 && end > start ? (start..<end, end) : nil
}

/// Only white space, or a title (after a space) and then only white space, follows the destination.
private func hasOnlyATitleAfter(_ s: Scalars, _ destinationEnd: Int) -> Bool {
    var end = destinationEnd
    while end < s.count, isSpace(s[end]) { end += 1 }
    if end == s.count { return true }
    guard end > destinationEnd, s[end] == "\"" || s[end] == "'" || s[end] == "(" else { return false }
    return closesTitle(s, end)
}

/// The title that starts at `open` ends before the end of the line and only white space follows it.
private func closesTitle(_ s: Scalars, _ open: Int) -> Bool {
    let close: Unicode.Scalar = s[open] == "(" ? ")" : s[open]
    var j = open + 1
    while j < s.count, s[j] != close { j += s[j] == "\\" ? 2 : 1 }
    return j < s.count && s[(j + 1)...].allSatisfy(isSpace)
}

/// End (exclusive) of the reference link or image whose text is `text` (from its `[` to its `]`; `bang` when a `!`
/// is in front of it), nil when it is none: `[text][label]`, `[label][]` or `[label]` with a defined label.
/// Links cannot contain links (an image can).
func referenceEnd(_ s: Scalars, text: ClosedRange<Int>, bang: Bool, _ hi: Int, _ labels: ReferenceLabels) -> Int? {
    let (open, close) = (text.lowerBound, text.upperBound)
    guard let target = referenceTarget(s, open: open, close: close, hi), labels.contains(target.key) else { return nil }
    if !bang, containsLink(s, open + 1, close, hi, labels) { return nil }
    return target.end
}

private func referenceTarget(_ s: Scalars, open: Int, close: Int, _ hi: Int) -> (key: String, end: Int)? {
    let textKey = referenceLabelEnd(s, open, hi) == close ? referenceKey(s[(open + 1)..<close]) : nil
    var key = textKey
    var end = close + 1
    if close + 2 < hi, s[close + 1] == "[", s[close + 2] == "]" {
        end = close + 3
    } else if close + 1 < hi, s[close + 1] == "[", let close2 = referenceLabelEnd(s, close + 1, hi) {
        end = close2 + 1
        key = referenceKey(s[(close + 2)..<close2])
    }
    guard let key, !key.isEmpty else { return nil }
    return (key, end)
}

/// Whether `s[lo..<hi]` holds a link of its own: an inline link or a defined reference.
private func containsLink(_ s: Scalars, _ lo: Int, _ hi: Int, _ lineEnd: Int, _ labels: ReferenceLabels) -> Bool {
    var i = lo
    while i < hi {
        switch s[i] {
        case "\\":
            i += 2
        case "`":
            i = codeSpanEnd(s, i, hi) ?? i + backtickRun(s, i, hi)
        case "[":
            if i + 1 < hi, s[i + 1] == "[" {
                i += 2
                continue
            }
            if let close = bracketEnd(s, i, hi) {
                if close + 1 < lineEnd, s[close + 1] == "(", linkEnd(s, i, lineEnd) != nil { return true }
                if let target = referenceTarget(s, open: i, close: close, lineEnd), labels.contains(target.key) {
                    return true
                }
            }
            i += 1
        default:
            i += 1
        }
    }
    return false
}

// swiftlint:enable identifier_name
