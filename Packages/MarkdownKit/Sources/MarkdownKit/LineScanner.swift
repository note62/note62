// swiftlint:disable identifier_name
// Index arithmetic over scalar arrays reads best with short names.

import Foundation

/// Scans one line: block structure (a small CommonMark subset, the same as `TasksKit` uses to find tasks),
/// then the inline elements of its text. Containers (blockquote, list item) are kept on a stack, every line
/// first has to continue the open containers from the outside in, the unmatched ones end, then new ones may
/// start. Leaf blocks are fenced code (which ends with its container), indented code, comments and paragraphs.
///
/// Not supported (as in `TasksKit`, docs/07): HTML blocks, multi-line `<!-- -->`, a task that does not come right
/// after the first list marker.
struct LineScanner {
    let s: Scalars
    let number: Int
    let overrides: Overrides
    /// Text of the next line, for tables, block IDs, setext underlines and the destination of a definition.
    let nextLine: () -> Scalars?
    /// The last character of the next line that is not a space (UTF-16), nil when it has none: a line can only be
    /// a setext underline when it ends in `=` or `-`.
    let nextTail: UInt16?
    /// The keys of the link labels defined in the note: `[label]` is a link only when its label is in it.
    let references: Set<String>
    /// False when scanning the next line only to learn what it is: no inline tokens, no further peeking.
    let isPrimary: Bool
    var state: BlockState

    var out = LineScan()
    private var quoteMarks: [(level: Int, index: Int)] = []

    init(
        _ s: Scalars, number: Int, state: BlockState, overrides: Overrides, references: Set<String> = [],
        isPrimary: Bool = true, nextTail: UInt16? = nil, nextLine: @escaping () -> Scalars?
    ) {
        self.s = s
        self.number = number
        self.state = state
        self.overrides = overrides
        self.references = references
        self.isPrimary = isPrimary
        self.nextTail = nextTail
        self.nextLine = nextLine
    }

    mutating func run() -> LineScan {
        let pendingHeader = state.headerCells
        state.headerCells = 0
        let pendingText = state.openText
        state.openText = false
        let pendingDefinition = state.definition
        state.definition = .none
        let bom = number == 0 && s.first == "\u{FEFF}" ? 1 : 0
        var cursor = Cursor(index: bom, column: 0)

        if frontmatterLine(from: bom) { return out }

        let openCount = state.stack.count
        let matched = matchContainers(&cursor)
        out.matchedAll = matched == openCount
        out.matched = matched
        if pendingDefinition != .none, matched == openCount, continueDefinition(pendingDefinition, cursor) {
            return finish()
        }

        // Inside fenced code: the fence ends with its container or with a closing fence.
        if let open = state.fence {
            if matched < open.depth {
                state.fence = nil
            } else {
                fencedLine(open, cursor)
                return finish()
            }
        }
        // Inside a display math block: it ends with a `$$` or with its container.
        if let depth = state.mathDepth {
            if matched < depth {
                state.mathDepth = nil
                out.mathAborted = true
            } else {
                mathLine(cursor)
                return finish()
            }
        }
        // A line that is text of the paragraph before and starts no block belongs to it although it does not
        // continue the containers around it (a lazy continuation line): they stay open.
        if matched < openCount, state.paragraph, !state.table, !state.comment, continuesParagraphLazily(cursor) {
            out.matchedAll = true
            out.matched = openCount
            textLine(cursor, skipSpaces(s, cursor), NewItems(), pendingHeader: pendingHeader, lazy: true)
            return finish()
        }
        if matched < openCount { state.table = false }
        state.stack.removeLast(openCount - matched)

        // A line that starts inside a comment is not parsed as markdown.
        if state.comment {
            out.kind = .comment
            state.table = false
            emitText(from: cursor.index, isTask: false)
            return finish()
        }

        let leaf = openContainers(&cursor)
        leafLine(cursor, leaf, pendingHeader: pendingHeader, pendingText: pendingText)
        return finish()
    }

    // MARK: Containers

    /// How many of the open containers this line continues; moves `cursor` past their markers and indentation.
    private mutating func matchContainers(_ cursor: inout Cursor) -> Int {
        var matched = 0
        for (level, container) in state.stack.enumerated() {
            let next = skipSpaces(s, cursor)
            if container.isQuote {
                guard next.index < s.count, s[next.index] == ">", next.column - cursor.column <= 3 else { break }
                quoteMarks.append((level, next.index))
                cursor = step(s, next)
                if cursor.index < s.count, isSpace(s[cursor.index]) { cursor = step(s, cursor) }
            } else if next.index >= s.count {
                // a blank line continues list items
            } else if next.column >= cursor.column + container.content {
                cursor = move(s, cursor, toColumn: cursor.column + container.content)
            } else {
                break
            }
            matched += 1
        }
        return matched
    }

    private struct NewItems {
        var bullet: Range<Int>?
        var lists = 0
    }

    /// Starts new blockquotes and list items; returns what was found about list markers.
    private mutating func openContainers(_ cursor: inout Cursor) -> NewItems {
        var items = NewItems()
        // A failed thematic break scan from one marker also fails from the next one with the same character that is
        // not past the place where it stopped; otherwise `- - - ... x` rescans the rest of the line per marker.
        var missed: (char: Unicode.Scalar, failedAt: Int)?
        while true {
            let next = skipSpaces(s, cursor)
            guard next.index < s.count, next.column - cursor.column < 4 else { break }
            if missed.map({ $0.char != s[next.index] || next.index > $0.failedAt }) ?? true {
                let scan = thematicBreakScan(s, from: next.index)
                if scan.isBreak { break }
                missed = (s[next.index], scan.failedAt)
            }
            if s[next.index] == ">" {
                state.stack.append(Container(isQuote: true))
                out.openedContainer = true
                state.paragraph = false
                quoteMarks.append((state.stack.count - 1, next.index))
                cursor = step(s, next)
                if cursor.index < s.count, isSpace(s[cursor.index]) { cursor = step(s, cursor) }
                if let end = calloutEnd(from: cursor.index) {
                    state.stack[state.stack.count - 1].isCallout = true
                    out.tokens.append(RawToken(kind: .calloutMarker, lo: cursor.index, hi: end))
                }
            } else if let end = scanBulletEnd(s, from: next.index), end == s.count || isSpace(s[end]) {
                let bulletEnd = next.column + end - next.index
                let gap = skipSpaces(s, Cursor(index: end, column: bulletEnd))
                let blankRest = gap.index >= s.count
                // An empty item and an ordered one that does not start with 1 cannot interrupt a paragraph (one that
                // this line continues: after an item that ended, the paragraph is not open any more).
                let cannotInterrupt = blankRest || orderedNumber(s, from: next.index, end: end).map { $0 != 1 } ?? false
                if cannotInterrupt && state.paragraph && items.lists == 0 && out.matchedAll { break }
                let spaces = gap.column - bulletEnd
                let content = blankRest || spaces == 0 || spaces > 4 ? bulletEnd + 1 : bulletEnd + spaces
                state.stack.append(Container(isQuote: false, content: content - cursor.column))
                out.openedContainer = true
                out.tokens.append(RawToken(kind: .listMarker, lo: next.index, hi: end))
                items.bullet = next.index..<end
                items.lists += 1
                cursor = move(s, Cursor(index: end, column: bulletEnd), toColumn: content)
                state.paragraph = false
            } else {
                break
            }
        }
        return items
    }

    /// End of `[!name]{attributes}` with an optional `+` or `-` at `from`, when it is followed by a space or the line
    /// end. The name is any text without `]` (not only spaces), the attributes are optional and have no braces inside.
    private func calloutEnd(from: Int) -> Int? {
        guard from + 3 < s.count, s[from] == "[", s[from + 1] == "!" else { return nil }
        var i = from + 2
        var hasName = false
        while i < s.count, s[i] != "]" {
            if !CalloutVocabulary.isTrimmedSpace(s[i]) { hasName = true }
            i += 1
        }
        guard hasName, i < s.count else { return nil }
        i += 1
        if i < s.count, s[i] == "{" {
            var close = i + 1
            while close < s.count, s[close] != "}", s[close] != "{" { close += 1 }
            guard close < s.count, s[close] == "}" else { return nil }
            i = close + 1
        }
        if i < s.count, s[i] == "+" || s[i] == "-" { i += 1 }
        return i == s.count || isSpace(s[i]) ? i : nil
    }

    // MARK: Leaf blocks

    private mutating func fencedLine(_ open: Fence, _ cursor: Cursor) {
        out.kind = .code
        out.insideFence = true
        let next = skipSpaces(s, cursor)
        out.tokens.append(RawToken(kind: .codeBlock, lo: cursor.index, hi: toLineEnd))
        if next.column - cursor.column < 4, closesFence(s, from: next.index, (open.char, open.length)) {
            state.fence = nil
            out.tokens.append(
                RawToken(kind: .codeFence, lo: next.index, hi: next.index + fenceRun(s, from: next.index)!.length))
        }
        state.paragraph = false
    }

    private mutating func leafLine(_ cursor: Cursor, _ items: NewItems, pendingHeader: Int, pendingText: Bool) {
        let first = skipSpaces(s, cursor)
        guard first.index < s.count else {
            state.paragraph = false
            state.table = false
            out.kind = .blank
            return
        }
        let indent = first.column - cursor.column
        if indent >= 4, !state.paragraph {
            state.table = false
            out.kind = .code
            out.tokens.append(RawToken(kind: .indentedCode, lo: cursor.index, hi: toLineEnd))
            return
        }
        if indent < 4, let opened = opensFence(s, from: first.index) {
            openFence(opened, at: first.index, cursor)
            return
        }
        if indent < 4, !overrides.ignoredMath.contains(number), let closed = mathOpening(at: first.index) {
            state.table = false
            state.paragraph = false
            out.kind = .math
            out.tokens.append(RawToken(kind: .mathBlock, lo: cursor.index, hi: toLineEnd))
            if !closed { state.mathDepth = state.stack.count }
            return
        }
        let canUnderline = indent < 4 && pendingText && out.matchedAll && !out.openedContainer
        if canUnderline, let underline = setextUnderline(at: first.index) {
            state.table = false
            state.paragraph = false
            out.kind = .setextUnderline
            out.setextLevel = underline.level
            out.tokens.append(RawToken(kind: .headingMarker, lo: first.index, hi: underline.end))
            return
        }
        if indent < 4, isThematicBreak(s, from: first.index) {
            state.table = false
            state.paragraph = false
            out.kind = .thematic
            out.tokens.append(RawToken(kind: .thematicBreak, lo: cursor.index, hi: toLineEnd))
            return
        }
        if indent < 4, let heading = headingLine(at: first.index) {
            state.table = false
            out.kind = .heading
            out.tokens.append(RawToken(kind: .heading(level: heading.level), lo: cursor.index, hi: toLineEnd))
            out.tokens.append(RawToken(kind: .headingMarker, lo: first.index, hi: first.index + heading.level))
            emitText(from: heading.textStart, isTask: false)
            state.paragraph = false
            return
        }
        textLine(cursor, first, items, pendingHeader: pendingHeader)
    }

    /// A paragraph line, a list item line, or a table row.
    private mutating func textLine(
        _ cursor: Cursor, _ first: Cursor, _ items: NewItems, pendingHeader: Int, lazy: Bool = false
    ) {
        var textStart = cursor.index
        var task: TaskMarkerState?
        if items.lists == 1, let bullet = items.bullet {
            // The checkbox follows the marker: `[ ]`, `[@]`, `[x]`, `[-]`, then a space or the line end.
            let i = first.index
            if let marker = checkbox(at: i), bullet.upperBound <= i {
                task = marker
                out.tokens.append(RawToken(kind: .taskCheckbox(marker), lo: i, hi: i + 3))
                textStart = i + 3
                if textStart < s.count {
                    out.tokens.append(RawToken(kind: .taskText(marker), lo: textStart, hi: s.count))
                }
            }
        }
        if task == nil, items.lists == 0, isTocLine(from: first.index) {
            out.tokens.append(RawToken(kind: .toc, lo: first.index, hi: s.count))
            out.kind = .text
            state.paragraph = true
            return
        }
        // A link reference definition starts a block (it cannot interrupt a paragraph, a footnote can).
        let kind =
            task == nil && items.lists <= 1
            ? definition(at: first.index, paragraphOpen: state.paragraph, startsItem: items.lists == 1) : nil
        if let kind {
            state.table = false
            out.kind = .definition
            if kind == .footnote { state.paragraph = true }
            return
        }
        // Table delimiter row, body row.
        if task == nil {
            let isDelimiter = !lazy && pendingHeader > 0 && delimiterCellCount(s, from: first.index) == pendingHeader
            if isDelimiter, out.matchedAll, !out.openedContainer {
                state.table = true
                state.paragraph = true
                out.kind = .tableDelimiter
                out.tokens.append(RawToken(kind: .tableDelimiter, lo: cursor.index, hi: toLineEnd))
                emitSeparators(from: first.index, mask: nil)
                return
            }
            if state.table, out.matchedAll, !out.openedContainer {
                out.kind = .tableRow
                out.tokens.append(RawToken(kind: .tableRow, lo: cursor.index, hi: toLineEnd))
                state.paragraph = true
                emitText(from: textStart, isTask: false, separators: true)
                return
            }
        }
        state.table = false
        out.kind = .text
        // A lazy line is paragraph text: no table starts in it.
        let candidate = task == nil && isPrimary && !lazy ? tableCellCount(s, from: textStart) : nil
        // The probe of the next line (block ID, table header) has to see this line as a paragraph.
        state.paragraph = true
        emitText(from: textStart, isTask: task != nil, allowBlockID: true)
        if let cells = candidate, !state.comment, confirmHeader(cells: cells) {
            out.kind = .tableHeader
            out.tokens.append(RawToken(kind: .tableHeader, lo: cursor.index, hi: toLineEnd))
            emitSeparators(from: textStart, mask: lastMask)
            return
        }
        // Plain text: an underline on the next line makes it a setext heading (only this last line is the heading
        // for the editor, a paragraph of several lines is not looked at further).
        state.openText = task == nil
        if task == nil, isPrimary, !state.comment, let level = setextLevelOfNextLine() {
            out.kind = .setextHeading
            out.tokens.removeAll { $0.kind == .blockID }
            out.tokens.append(RawToken(kind: .heading(level: level), lo: cursor.index, hi: toLineEnd))
        }
    }

    /// The state of a checkbox `[ ]`, `[@]`, `[x]`, `[-]`, `[~]` at `i`, followed by a space or the line end.
    private func checkbox(at i: Int) -> TaskMarkerState? {
        guard i + 3 <= s.count, s[i] == "[", s[i + 2] == "]", i + 3 == s.count || isSpace(s[i + 3]) else { return nil }
        return Self.taskState(s[i + 1])
    }

    private static func taskState(_ c: Unicode.Scalar) -> TaskMarkerState? {
        switch c {
        case " ": .open
        case "@": .inProgress
        case "x", "X": .done
        case "-": .cancelled
        case "~": .postponed
        default: nil
        }
    }

    private func isTocLine(from i: Int) -> Bool {
        // `${toc}`, compared in place: this runs for every text line.
        guard i + 6 <= s.count, s[i] == "$", s[i + 1] == "{", s[i + 2] == "t", s[i + 3] == "o", s[i + 4] == "c",
            s[i + 5] == "}"
        else { return false }
        return s[(i + 6)...].allSatisfy(isSpace)
    }

    /// The next line is the delimiter row of a table whose header has `cells` cells.
    private mutating func confirmHeader(cells: Int) -> Bool {
        guard let next = nextLine() else { return false }
        var probe = state
        probe.headerCells = cells
        var scanner = LineScanner(next, number: number + 1, state: probe, overrides: overrides, isPrimary: false) {
            nil
        }
        guard scanner.run().kind == .tableDelimiter else { return false }
        state.headerCells = cells
        return true
    }

    /// The block that contains this line ends here: the next line does not continue its paragraph.
    private func blockEnds() -> Bool {
        guard let next = nextLine() else { return true }
        var scanner = LineScanner(next, number: number + 1, state: state, overrides: overrides, isPrimary: false) {
            nil
        }
        let result = scanner.run()
        return !(result.kind == .text && result.matchedAll && !result.openedContainer)
    }

    // MARK: Comments and inline text

    private var lastMask: ScanMask?

    /// Toggles the `%%` comment state over the line and scans the text between comments for inline elements.
    mutating func emitText(
        from start: Int, isTask: Bool, allowBlockID: Bool = false, separators: Bool = false
    ) {
        // The marker of a callout `[!name]{…}±` is no text: its braces hold classes, so a `[[link]]`, a `#tag`, a `%%` or a
        // backtick in them is nothing (the preview drops the braces). The text of the line starts behind it, and the
        // comments and code spans are looked for in the line with the marker blanked out (so a backtick in the braces
        // pairs with none in the title).
        let calloutMarker = out.tokens.last { $0.kind == .calloutMarker && $0.lo >= start }
        var scanned = s
        if let calloutMarker { for index in calloutMarker.lo..<calloutMarker.hi { scanned[index] = " " } }
        let spans = CodeSpans(scanned)
        var start = start
        if let calloutMarker { start = max(start, calloutMarker.hi) }
        var segments: [Range<Int>] = []
        var current = start
        var inComment = state.comment
        var commentStart = start
        var opener: Int?
        let markers = commentMarkers(scanned, spans).filter { marker in
            overrides.ignoredMarkers.isEmpty || !overrides.ignoredMarkers.contains([number, marker])
        }
        for marker in markers {
            if inComment {
                out.tokens.append(RawToken(kind: .comment, lo: commentStart, hi: marker + 2))
                inComment = false
                current = marker + 2
            } else {
                if marker > current { segments.append(current..<marker) }
                inComment = true
                commentStart = marker
                opener = marker
            }
        }
        if inComment {
            out.tokens.append(RawToken(kind: .comment, lo: min(commentStart, s.count), hi: s.count))
            out.openComment = opener
        } else if current < s.count {
            segments.append(current..<s.count)
        }
        state.comment = inComment
        guard isPrimary else { return }

        // Very long lines (minified text, a pasted blob) get block tokens only: the inline scanners are not linear
        // in the worst case.
        guard s.count <= InlineScanner.maxLineLength else { return }
        var inline = InlineScanner(s, isTask: isTask, spans: spans, references: references)
        for segment in segments { inline.run(segment.lowerBound, segment.upperBound) }
        out.tokens.append(contentsOf: inline.tokens)
        out.candidates.append(contentsOf: inline.candidates)
        lastMask = inline.mask
        if separators { emitSeparators(from: start, mask: inline.mask) }

        guard allowBlockID, !inComment, let last = segments.last, last.upperBound == s.count else { return }
        if let id = inline.blockID(in: last), blockEnds() {
            out.tokens.append(RawToken(kind: .blockID, lo: id.lowerBound, hi: id.upperBound))
        }
    }

    private mutating func emitSeparators(from start: Int, mask: ScanMask?) {
        for pipe in unescapedPipes(s, from: start) where !(mask?[pipe] ?? false) {
            out.tokens.append(RawToken(kind: .tableSeparator, lo: pipe, hi: pipe + 1))
        }
    }

    // MARK: Result

    private mutating func finish() -> LineScan {
        // Marks of the quotes that are still open.
        var marks: [Int] = []
        var callout = false
        for mark in quoteMarks where mark.level < state.stack.count {
            marks.append(mark.index)
            callout = callout || state.stack[mark.level].isCallout
        }
        for index in marks { out.tokens.append(RawToken(kind: .quoteMarker, lo: index, hi: index + 1)) }
        if let first = marks.min() {
            out.tokens.append(RawToken(kind: callout ? .callout : .quote, lo: first, hi: toLineEnd))
        }
        return out
    }
}

// swiftlint:enable identifier_name
