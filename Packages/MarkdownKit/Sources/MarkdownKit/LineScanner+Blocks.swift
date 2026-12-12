// Index arithmetic over scalar arrays reads best with short names.

import Foundation

/// The block elements of #181 that the line scanner recognises: setext headings, display math blocks, link
/// reference definitions and footnotes.
extension LineScanner {
    /// A setext underline: `=` or `-` characters only, then spaces. Returns the level (1 for `=`, 2 for `-`) and
    /// the end of the run.
    func setextUnderline(at i: Int) -> (level: Int, end: Int)? {
        guard i < s.count, s[i] == "=" || s[i] == "-" else { return nil }
        var end = i
        while end < s.count, s[end] == s[i] { end += 1 }
        guard s[end...].allSatisfy(isSpace) else { return nil }
        return (s[i] == "=" ? 1 : 2, end)
    }

    /// A `$$` at `i` (not followed by another `$`) that opens a display math block: returns whether the block is
    /// closed on the same line (`$$x$$`), nil when the line is not the start of a block (a `$$` that is followed by
    /// text after the second one is inline math). A block that is never closed is plain text (docs/02), which the
    /// tokenizer decides in a full pass, see `Overrides.ignoredMath`.
    func mathOpening(at i: Int) -> Bool? {
        guard i + 1 < s.count, s[i] == "$", s[i + 1] == "$" else { return nil }
        if i + 2 < s.count, s[i + 2] == "$" { return nil }
        var count = 0
        var lastStart = 0
        var j = i + 2
        while j + 1 < s.count {
            if s[j] == "$", s[j + 1] == "$" {
                count += 1
                lastStart = j
                j += 2
            } else {
                j += 1
            }
        }
        if count == 0 { return false }
        return count == 1 && s[(lastStart + 2)...].allSatisfy(isSpace) ? true : nil
    }

    /// A line inside a display math block.
    mutating func mathLine(_ cursor: Cursor) {
        out.kind = .math
        out.insideMath = true
        out.tokens.append(RawToken(kind: .mathBlock, lo: cursor.index, hi: toLineEnd))
        var j = cursor.index
        while j + 1 < s.count {
            if s[j] == "$", s[j + 1] == "$" {
                state.mathDepth = nil
                break
            }
            j += 1
        }
        state.paragraph = false
    }

    enum DefinitionKind { case link, footnote }

    /// Records a definition that fills the line from `i` on (`[label]: /url "title"`, `[^1]: text`).
    mutating func definition(at i: Int, paragraphOpen: Bool, startsItem: Bool) -> DefinitionKind? {
        if let note = LinkReferences.footnoteDefinition(s, from: i) {
            out.defined = [note.key]
            out.tokens.append(RawToken(kind: .linkDefinition, lo: i, hi: note.end))
            emitText(from: note.end, isTask: false)
            return .footnote
        }
        // A `%%` in the line may open a comment: leave such a line to the text scanner.
        guard !paragraphOpen, let link = LinkReferences.definition(s, from: i) else { return nil }
        guard !isNote62Syntax(link, startsItem: startsItem), commentMarkers(s, CodeSpans(s)).isEmpty else { return nil }
        out.defined = [link.key]
        out.tokens.append(RawToken(kind: .linkDefinition, lo: i, hi: link.label.upperBound + 2))
        if !link.destination.isEmpty {
            out.tokens.append(
                RawToken(kind: .linkTarget, lo: link.destination.lowerBound, hi: link.destination.upperBound))
        }
        state.paragraph = false
        return .link
    }

    /// What Note62 reads differently from a definition: `[Source]: [[Note]]` keeps its wikilink (a back link must
    /// not go away), and in a list item `- [x]: done` is a task state with text and not the label `x` (docs/02).
    private func isNote62Syntax(_ link: LinkReferences.Definition, startsItem: Bool) -> Bool {
        let target = link.destination
        if target.count >= 4, s[target.lowerBound] == "[", s[target.lowerBound + 1] == "[" { return true }
        // An embed, `![[image.png]]`.
        if target.count >= 5, s[target.lowerBound] == "!", s[target.lowerBound + 1] == "[", s[target.lowerBound + 2] == "[" {
            return true
        }
        guard startsItem, link.label.count == 1 else { return false }
        return " @xX-".unicodeScalars.contains(s[link.label.lowerBound])
    }

    /// The level of the setext heading that the next line underlines, nil when it is not an underline.
    mutating func setextLevelOfNextLine() -> Int? {
        guard nextTail == 0x3D || nextTail == 0x2D, let next = nextLine() else { return nil }
        var scanner = LineScanner(next, number: number + 1, state: state, overrides: overrides, isPrimary: false) {
            nil
        }
        let result = scanner.run()
        return result.kind == .setextUnderline ? result.setextLevel : nil
    }

    mutating func openFence(_ run: (char: Unicode.Scalar, length: Int), at index: Int, _ cursor: Cursor) {
        state.fence = Fence(char: run.char, length: run.length, depth: state.stack.count)
        state.paragraph = false
        state.table = false
        out.kind = .code
        out.tokens.append(RawToken(kind: .codeBlock, lo: cursor.index, hi: toLineEnd))
        out.tokens.append(RawToken(kind: .codeFence, lo: index, hi: index + run.length))
        var info = index + run.length
        while info < s.count, isSpace(s[info]) { info += 1 }
        var end = info
        while end < s.count, !isSpace(s[end]) { end += 1 }
        if end > info { out.tokens.append(RawToken(kind: .codeLanguage, lo: info, hi: end)) }
    }

    func headingLine(at i: Int) -> (level: Int, textStart: Int)? {
        guard s[i] == "#" else { return nil }
        var end = i
        while end < s.count, s[end] == "#" { end += 1 }
        guard end - i <= 6, end == s.count || isSpace(s[end]) else { return nil }
        var text = end
        while text < s.count, isSpace(s[text]) { text += 1 }
        return (end - i, text)
    }
}
