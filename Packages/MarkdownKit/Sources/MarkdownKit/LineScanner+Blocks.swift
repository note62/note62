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

    /// Whether a line that does not continue all open containers is a lazy continuation line of the paragraph
    /// before it (`cursor` is behind the containers that it does continue): it is plain text, so it starts no block.
    /// A list item starts a block here even when it is empty or does not start with 1, because the paragraph is
    /// inside a container that this line does not continue and so it is not the paragraph that the item interrupts.
    func continuesParagraphLazily(_ cursor: Cursor) -> Bool {
        let first = skipSpaces(s, cursor)
        guard first.index < s.count else { return false }
        if first.column - cursor.column >= 4 { return true }
        let i = first.index
        if s[i] == ">" || isThematicBreak(s, from: i) || headingLine(at: i) != nil || opensFence(s, from: i) != nil {
            return false
        }
        if let end = scanBulletEnd(s, from: i), end == s.count || isSpace(s[end]) { return false }
        if !overrides.ignoredMath.contains(number), mathOpening(at: i) != nil { return false }
        if startsHTMLComment(at: i) { return false }
        return LinkReferences.footnoteDefinition(s, from: i) == nil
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

    func isTocLine(from i: Int) -> Bool {
        // `${toc}`, compared in place: this runs for every text line.
        guard i + 6 <= s.count, s[i] == "$", s[i + 1] == "{", s[i + 2] == "t", s[i + 3] == "o", s[i + 4] == "c",
            s[i + 5] == "}"
        else { return false }
        return s[(i + 6)...].allSatisfy(isSpace)
    }

    /// `<!--` at `i`: the start of an HTML block of type 2 (CommonMark), which can interrupt a paragraph.
    func startsHTMLComment(at i: Int) -> Bool {
        i + 3 < s.count && s[i] == "<" && s[i + 1] == "!" && s[i + 2] == "-" && s[i + 3] == "-"
    }

    /// Inside an HTML comment block: the line belongs to it unless its container has ended (then the block ends
    /// before the line). Returns whether the line was scanned as a line of the block.
    mutating func continuesHTMLComment(_ cursor: Cursor, matched: Int) -> Bool {
        guard let depth = state.htmlCommentDepth else { return false }
        if matched < depth {
            state.htmlCommentDepth = nil
            return false
        }
        htmlCommentLine(from: cursor.index, startsAt: cursor.index)
        return true
    }

    /// Starts an HTML comment block on this line when it begins with `<!--`. Returns whether it did.
    mutating func opensHTMLComment(_ cursor: Cursor, _ first: Cursor) -> Bool {
        guard startsHTMLComment(at: first.index) else { return false }
        state.htmlCommentDepth = state.stack.count
        htmlCommentLine(from: cursor.index, startsAt: first.index)
        return true
    }

    /// A line of an HTML comment block (the first one or a later one): one `.comment` token over the line, no
    /// Markdown inside. The block ends with the first line that has `-->` at or after `from` (a `<!-->` on the
    /// start line closes it, as in CommonMark, so the search starts at the `<`).
    mutating func htmlCommentLine(from start: Int, startsAt from: Int) {
        out.kind = .htmlComment
        out.tokens.append(RawToken(kind: .comment, lo: start, hi: toLineEnd))
        var i = from
        while i + 2 < s.count {
            if s[i] == "-", s[i + 1] == "-", s[i + 2] == ">" {
                state.htmlCommentDepth = nil
                break
            }
            i += 1
        }
        state.paragraph = false
        state.table = false
    }

    enum DefinitionKind { case link, footnote }

    /// Records a definition that starts on the line from `i` on (`[label]: /url "title"`, `[label]:` with the
    /// destination on the next line, `[^1]: text`).
    mutating func definition(at i: Int, paragraphOpen: Bool, startsItem: Bool) -> DefinitionKind? {
        if let note = LinkReferences.footnoteDefinition(s, from: i) {
            out.defined = [note.key]
            out.tokens.append(RawToken(kind: .linkDefinition, lo: i, hi: note.end))
            emitText(from: note.end, isTask: false)
            return .footnote
        }
        // A `%%` in the line may open a comment: leave such a line to the text scanner.
        guard !paragraphOpen else { return nil }
        if let link = LinkReferences.definition(s, from: i) {
            guard !isNote62Syntax(label: link.label, target: link.destination, startsItem: startsItem),
                commentMarkers(s, CodeSpans(s)).isEmpty
            else { return nil }
            out.defined = [link.key]
            out.tokens.append(RawToken(kind: .linkDefinition, lo: i, hi: link.label.upperBound + 2))
            if !link.destination.isEmpty {
                out.tokens.append(
                    RawToken(kind: .linkTarget, lo: link.destination.lowerBound, hi: link.destination.upperBound))
            }
            state.paragraph = false
            if link.title == nil { state.definition = .title }
            return .link
        }
        // `[label]:` alone: a definition when the next line is its destination.
        guard let opening = LinkReferences.definitionOpening(s, from: i),
            !isNote62Syntax(label: opening.label, target: nil, startsItem: startsItem),
            commentMarkers(s, CodeSpans(s)).isEmpty, nextLineIsDestination()
        else { return nil }
        out.defined = [opening.key]
        out.tokens.append(RawToken(kind: .linkDefinition, lo: i, hi: opening.label.upperBound + 2))
        state.paragraph = false
        state.definition = .destination
        return .link
    }

    /// What Note62 reads differently from a definition: `[Source]: [[Note]]` keeps its wikilink (a back link must
    /// not go away), and in a list item `- [x]: done` is a task state with text and not the label `x` (docs/02).
    private func isNote62Syntax(label: Range<Int>, target: Range<Int>?, startsItem: Bool) -> Bool {
        if let target, isWikiTarget(target) { return true }
        guard startsItem, label.count == 1 else { return false }
        return " @xX-".unicodeScalars.contains(s[label.lowerBound])
    }

    /// A destination `[[Note]]` or `![[image.png]]`.
    private func isWikiTarget(_ target: Range<Int>) -> Bool {
        if target.count >= 4, s[target.lowerBound] == "[", s[target.lowerBound + 1] == "[" { return true }
        // An embed, `![[image.png]]`.
        let embed: Scalars = ["!", "[", "["]
        return target.count >= 5 && Array(s[target.lowerBound..<(target.lowerBound + 3)]) == embed
    }

    /// The next line is the destination of the definition `[label]:` on this line: what the line scan of it would
    /// make of it with `state.definition == .destination`.
    private func nextLineIsDestination() -> Bool {
        guard let next = nextLine() else { return false }
        // The state the line leaves behind: the definition ends a table (`textLine` does it after this call).
        var probe = state
        probe.definition = .destination
        probe.paragraph = false
        probe.table = false
        var scanner = LineScanner(next, number: number + 1, state: probe, overrides: overrides, isPrimary: false) {
            nil
        }
        return scanner.run().kind == .definitionPart
    }

    /// A line after a definition that adds to it: its destination (`[label]:` ended its line) or its title (it has
    /// none). The line has to be the next line of the paragraph that the definition was, so it continues all open
    /// containers, starts no block and has no `%%`. Returns whether it is one (and has been scanned).
    mutating func continueDefinition(_ stage: DefinitionStage, _ cursor: Cursor) -> Bool {
        let first = skipSpaces(s, cursor)
        guard first.index < s.count else { return false }
        var next = DefinitionStage.none
        var target: Range<Int>?
        if stage == .destination {
            guard let line = LinkReferences.destinationLine(s, from: first.index),
                !isWikiTarget(line.destination)
            else { return false }
            target = line.destination
            if line.title == nil { next = .title }
        } else if LinkReferences.titleLine(s, from: first.index) == nil {
            return false
        }
        guard commentMarkers(s, CodeSpans(s)).isEmpty, continuesTextOfParagraph() else { return false }
        out.kind = .definitionPart
        if let target, !target.isEmpty {
            out.tokens.append(RawToken(kind: .linkTarget, lo: target.lowerBound, hi: target.upperBound))
        }
        state.definition = next
        state.paragraph = false
        return true
    }

    /// The line is plain paragraph text after a paragraph line (not a block of its own, not a setext underline).
    private func continuesTextOfParagraph() -> Bool {
        var probe = state
        probe.paragraph = true
        probe.openText = true
        probe.definition = .none
        var scanner = LineScanner(s, number: number, state: probe, overrides: overrides, isPrimary: false) { nil }
        let result = scanner.run()
        return result.kind == .text && result.matchedAll && !result.openedContainer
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
