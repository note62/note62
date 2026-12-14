import Foundation

/// Incremental tokenizer for syntax highlighting (docs/03, "Zvýraznění syntaxe").
///
/// It keeps the text as UTF-16 code units and, per line, the tokens and the block context (open quotes and
/// list items, fenced code, comment, table) at its start and end. After an edit only the lines around it are
/// scanned again, and then as many following lines as it takes until the block context after a line equals
/// the one that was stored before: if the edit opens a code fence, that is the whole rest of the document.
/// The tokens are always equal to those of a fresh `MarkdownTokenizer(text)`.
///
/// ```swift
/// var tokenizer = MarkdownTokenizer(note)
/// let update = tokenizer.replace(10..<12, with: "x")   // UTF-16 offsets, as NSTextStorage reports edits
/// textStorage.apply(update.tokens, in: update.range)
/// ```
///
/// A `%%`, a frontmatter or a display math block `$$` that is never closed is plain text (docs/02). That depends
/// on the end of the document (of the note, the quote or the list item for `$$`), so a document with such an
/// element is tokenized in full after each edit.
///
/// Elements of the text itself (emphasis, code spans, links) never cross a line. Block recognition is the
/// subset of CommonMark that `TasksKit` uses; unsupported: HTML blocks and multi-line `<!-- -->`.
public struct MarkdownTokenizer: Sendable {
    /// What a call to `replace` or `continueRecompute` scanned again.
    public struct Update: Sendable {
        /// The range of the current text (UTF-16 offsets) whose tokens were recomputed. Whole lines.
        public var range: Range<Int>
        /// All tokens in `range`, in the order of `tokens`. Replace the old tokens in `range` with them.
        public var tokens: [Token]
        /// The block context at the end of the edited lines changed, so the lines after them were scanned
        /// again too (they are inside `range`). Typing a fence ` ``` ` is the typical case.
        public var contextChanged: Bool
        /// False when the `budget` ran out before the block context settled: the lines from `range.upperBound`
        /// on still have old tokens, and `continueRecompute` has to scan them.
        public var isComplete: Bool
    }

    private struct Line {
        var length: Int
        var contentLength: Int
        var startState = BlockState()
        var endState = BlockState()
        var kind = LineKind.blank
        var insideFence = false
        var insideMath = false
        var continuesParagraph = false
        var matched = 0
        /// The keys of the link labels and footnotes defined on the line, and of the references that it looked up.
        var defined: [String] = []
        var candidates: [String] = []
        /// Relative to the start of the line.
        var tokens: [Token] = []
    }

    private var units: [UInt16]
    private var lines: [Line] = []
    /// UTF-16 offset of the start of each line.
    private var starts: [Int] = []
    private var overrides = Overrides()
    /// A display math block was ended by its container without a closing `$$` since the last full pass.
    private var mathAbortSeen = false
    /// How many lines define each link label (`LinkReferences`), and the labels the lines were scanned with.
    private var labelCounts: [String: Int] = [:]
    private var references = Set<String>()

    /// The keys of the link labels that the definitions of the note define (footnotes excluded), for the tests
    /// that compare this with what the task parser (`TasksKit`) reads.
    var definedLinkLabels: Set<String> { Set(labelCounts.keys.filter { !$0.hasPrefix(LinkReferences.footnotePrefix) }) }
    /// First line whose stored start state may not match the end of the line before it.
    private var pending: Int?
    /// Lines (ascending) that look up a link label that was added or removed since they were scanned.
    private var staleLines: [Int] = []
    /// How many lines were scanned so far (for the tests that check that an edit scans few of them).
    private(set) var scannedLines = 0

    /// Tokenizes `text`.
    public init(_ text: String) {
        units = utf16Units(of: text)
        fullPass()
    }

    /// The text.
    public var text: String { String(decoding: units, as: UTF16.self) }

    /// Length of the text in UTF-16 code units.
    public var utf16Count: Int { units.count }

    /// True when the lines from some point on have old tokens and `continueRecompute` is needed.
    public var needsRecompute: Bool { hasOpenWork }

    /// All tokens of the text, ordered by start, outer before inner.
    public var tokens: [Token] { absoluteTokens(of: lines.indices) }

    /// What `MarkdownDocument` needs to know about each line, from the scan that produced the tokens.
    struct LineInfo {
        /// UTF-16 offset of the start of the line.
        var start: Int
        /// Length with the line terminator.
        var length: Int
        /// Length without the line terminator.
        var contentLength: Int
        var kind: LineKind
        /// The line starts inside a `%%` comment.
        var commentAtStart: Bool
        /// The line is a line of a fenced code block that was opened before (content or closing fence).
        var insideFence: Bool
        /// The line is a line of a display math block that was opened before.
        var insideMath: Bool
        /// The line is a paragraph line that continues the paragraph or list item text of the line before.
        var continuesParagraph: Bool
        /// How many containers (quotes, list items) of the line before the line continues.
        var matched: Int
        /// The number of containers open after the line.
        var stackDepth: Int
    }

    var lineInfos: [LineInfo] {
        lines.indices.map {
            LineInfo(
                start: starts[$0], length: lines[$0].length, contentLength: lines[$0].contentLength,
                kind: lines[$0].kind, commentAtStart: lines[$0].startState.comment,
                insideFence: lines[$0].insideFence, insideMath: lines[$0].insideMath,
                continuesParagraph: lines[$0].continuesParagraph,
                matched: lines[$0].matched, stackDepth: lines[$0].endState.stack.count)
        }
    }

    /// The text as UTF-16 code units.
    var codeUnits: [UInt16] { units }

    /// The tokens that intersect `range` (UTF-16 offsets).
    public func tokens(in range: Range<Int>) -> [Token] {
        guard !lines.isEmpty, range.lowerBound < range.upperBound else { return [] }
        let first = lineIndex(at: max(range.lowerBound, 0))
        var last = lineIndex(at: min(range.upperBound, units.count) - 1)
        last = max(last, first)
        return absoluteTokens(of: first..<(last + 1)).filter {
            $0.range.lowerBound < range.upperBound && $0.range.upperBound > range.lowerBound
        }
    }

    /// The fenced code block that has the line at `offset` (UTF-16 offset) among its lines, the fences included;
    /// nil for a line outside any fence. Reads the stored scan, so finish a pending recompute first or the
    /// answer may be out of date.
    public func codeBlockExtent(containingLineAt offset: Int) -> CodeBlockExtent? {
        guard !lines.isEmpty, offset >= 0, offset <= units.count else { return nil }
        var first = lineIndex(at: min(offset, max(units.count - 1, 0)))
        guard lines[first].insideFence || lines[first].endState.fence != nil else { return nil }
        // `insideFence` is set on the lines a fence opened earlier owns, so a new fence that follows a block cut off
        // by the end of its quote is a block of its own.
        while first > 0, lines[first].insideFence { first -= 1 }
        guard !lines[first].insideFence, lines[first].endState.fence != nil else { return nil }
        var last = first
        while last + 1 < lines.count, lines[last + 1].insideFence { last += 1 }
        let language = lines[first].tokens.first { $0.kind == .codeLanguage }
        let base = starts[first]
        return CodeBlockExtent(
            language: language.map { ($0.range.lowerBound + base)..<($0.range.upperBound + base) },
            lines: base..<(starts[last] + lines[last].length))
    }

    // MARK: Editing

    /// Replaces `range` (UTF-16 offsets, clamped to the text) with `replacement` and tokenizes the lines it
    /// affects. With a `budget`, at most that many lines after the edited ones are scanned; if the block
    /// context has not settled by then `isComplete` is false and `continueRecompute` has to be called (the
    /// editor does that for the invisible part of the document in the background). Another `replace` first
    /// finishes the open work on the block context; lines that wait for a link label stay stale, their numbers
    /// move with the edit.
    @discardableResult
    public mutating func replace(_ range: Range<Int>, with replacement: String, budget: Int? = nil) -> Update {
        // Work that is still open from an earlier `replace` is finished first and reported in this update.
        let carried = pending != nil ? continueRecompute(maxLines: nil)?.range : nil
        let lower = min(max(range.lowerBound, 0), units.count)
        let upper = min(max(range.upperBound, lower), units.count)
        let newLength = replacement.utf16.count
        let update = apply(lower..<upper, with: Array(replacement.utf16), budget: budget)
        guard let carried, update.range.count < units.count else { return update }
        // Where the finished lines are after the edit (positions inside the replaced text move to its start).
        func moved(_ position: Int) -> Int {
            position <= lower ? position : position >= upper ? position - (upper - lower) + newLength : lower
        }
        let low = min(update.range.lowerBound, moved(carried.lowerBound))
        let high = min(max(update.range.upperBound, moved(carried.upperBound)), units.count)
        guard low < high, !lines.isEmpty else { return update }
        let first = lineIndex(at: low)
        let last = lineIndex(at: high - 1)
        return Update(
            range: starts[first]..<(last + 1 < lines.count ? starts[last + 1] : units.count),
            tokens: absoluteTokens(of: first..<(last + 1)), contextChanged: true, isComplete: update.isComplete)
    }

    private mutating func apply(_ span: Range<Int>, with newUnits: [UInt16], budget: Int?) -> Update {
        let (lower, upper) = (span.lowerBound, span.upperBound)
        if !overrides.isEmpty || lines.isEmpty {
            units.replaceSubrange(lower..<upper, with: newUnits)
            fullPass()
            return Update(range: 0..<units.count, tokens: tokens, contextChanged: true, isComplete: true)
        }

        // Scan the line before the first affected one as well: a table header or a block ID depends on the
        // line after it. The affected lines run to the line that contains the end of the replaced range.
        let first = max(lineIndex(at: max(lower - 1, 0)) - 1, 0)
        var last = lineIndex(at: upper)
        var oldEnd = starts[last] + lines[last].length
        var region = Array(units[starts[first]..<lower]) + newUnits + Array(units[upper..<oldEnd])
        // A new `\r` at the end of the region joins a `\n` that starts the next line.
        while region.last == 0x0D, last + 1 < lines.count, units[oldEnd] == 0x0A {
            last += 1
            region.append(contentsOf: units[oldEnd..<(oldEnd + lines[last].length)])
            oldEnd += lines[last].length
        }

        let geometry = Self.geometry(of: region[...])
        units.replaceSubrange(lower..<upper, with: newUnits)
        for line in lines[first...last] { countLabels(removing: line.defined, adding: []) }
        shiftStale(replacing: first...last, with: geometry.count)
        lines.replaceSubrange(first...last, with: geometry.map { Line(length: $0.length, contentLength: $0.content) })
        rebuildStarts()
        guard !lines.isEmpty else { return Update(range: 0..<0, tokens: [], contextChanged: false, isComplete: true) }
        let from = geometry.isEmpty ? max(first - 1, 0) : first
        let end = process(from: from, regionEnd: first + geometry.count, budget: budget)
        return finishUpdate(from: from, end: end, contextChanged: end > first + geometry.count, budget: budget)
    }

    /// Scans on after a `replace` whose `budget` ran out (lines whose block context has not settled, and lines that
    /// look up a link label that was added or removed). Returns nil when nothing is pending.
    @discardableResult
    public mutating func continueRecompute(maxLines: Int?) -> Update? {
        if let from = pending {
            let end = process(from: from, regionEnd: from, budget: maxLines)
            return finishUpdate(from: from, end: end, contextChanged: true, budget: maxLines)
        }
        guard !staleLines.isEmpty else { return nil }
        let done = maxLines == nil ? rescanAllStale() : rescanStale(around: nil, limit: maxLines)
        guard let done else { return nil }
        return Update(
            range: starts[done.lowerBound]..<(done.upperBound < lines.count ? starts[done.upperBound] : units.count),
            tokens: absoluteTokens(of: done), contextChanged: true, isComplete: staleLines.isEmpty)
    }

    private var hasOpenWork: Bool { pending != nil || !staleLines.isEmpty }

    /// Whether the state at the end of the text means a `%%`, a frontmatter or a `$$` that is never closed.
    private func endDecidesAboutText(_ end: BlockState) -> Bool {
        end.comment || end.frontmatter || end.mathDepth != nil || mathAbortSeen
    }

    private mutating func finishUpdate(from: Int, end: Int, contextChanged: Bool, budget: Int?) -> Update {
        // The end of the document decides about an unclosed comment, frontmatter or `$$` block: do the full pass.
        if pending == nil, let last = lines.last, endDecidesAboutText(last.endState) {
            fullPass()
            return Update(range: 0..<units.count, tokens: tokens, contextChanged: true, isComplete: true)
        }
        settleLabels()
        var lines = from..<end
        var changed = contextChanged
        if !staleLines.isEmpty {
            // With a budget only the stale lines next to the edit are scanned now (one contiguous range, so the
            // editor does not paint a stretch of the note that did not change); `continueRecompute` takes the rest.
            let done = budget == nil ? rescanAllStale() : rescanStale(around: lines, limit: budget)
            if let done {
                lines = min(lines.lowerBound, done.lowerBound)..<max(lines.upperBound, done.upperBound)
                changed = true
            }
        }
        let complete = pending == nil && staleLines.isEmpty
        let lower = starts[lines.lowerBound]
        let upper = lines.upperBound < self.lines.count ? starts[lines.upperBound] : units.count
        return Update(
            range: lower..<upper, tokens: absoluteTokens(of: lines), contextChanged: changed, isComplete: complete)
    }

    // MARK: Scanning

    /// Scans lines from `from` on; the lines before `regionEnd` always, the others until the state in front
    /// of a line equals the one stored for it. Returns the index after the last scanned line.
    private mutating func process(from: Int, regionEnd: Int, budget: Int?) -> Int {
        var i = from
        var incoming = i == 0 ? BlockState() : lines[i - 1].endState
        var beyond = 0
        while i < lines.count {
            if i >= regionEnd {
                if lines[i].startState == incoming {
                    pending = nil
                    return i
                }
                if let budget, beyond >= budget {
                    pending = i
                    return i
                }
                beyond += 1
            }
            incoming = scan(line: i, from: incoming).state
            i += 1
        }
        pending = nil
        return i
    }

    private struct ScanResult {
        var state: BlockState
        var openComment: Int?
        var insideMath: Bool
        var mathAborted: Bool
    }

    private mutating func scan(line i: Int, from incoming: BlockState) -> ScanResult {
        scannedLines += 1
        let decoded = DecodedLine(units[starts[i]..<(starts[i] + lines[i].contentLength)])
        let nextRange = i + 1 < lines.count ? starts[i + 1]..<(starts[i + 1] + lines[i + 1].contentLength) : nil
        let source = units
        let next: () -> Scalars? = { nextRange.map { DecodedLine(source[$0]).scalars } }
        var tail: UInt16?
        if let range = nextRange {
            var end = range.upperBound
            while end > range.lowerBound, units[end - 1] == 0x20 || units[end - 1] == 0x09 { end -= 1 }
            if end > range.lowerBound { tail = units[end - 1] }
        }
        var scanner = LineScanner(
            decoded.scalars, number: i, state: incoming, overrides: overrides, references: references,
            nextTail: tail, nextLine: next)
        let result = scanner.run()

        let tokens = Self.lineTokens(result.tokens, decoded: decoded, lineLength: lines[i].length)
        lines[i].startState = incoming
        lines[i].endState = scanner.state
        lines[i].kind = result.kind
        lines[i].insideFence = result.insideFence
        lines[i].insideMath = result.insideMath
        lines[i].matched = result.matched
        // The same test the scanner uses to see whether a block goes on in the next line.
        lines[i].continuesParagraph =
            (result.kind == .text || result.kind == .setextHeading) && result.matchedAll && !result.openedContainer
        lines[i].tokens = tokens
        countLabels(removing: lines[i].defined, adding: result.defined)
        lines[i].defined = result.defined
        lines[i].candidates = result.candidates
        if result.mathAborted { mathAbortSeen = true }
        return ScanResult(
            state: scanner.state, openComment: result.openComment, insideMath: result.insideMath,
            mathAborted: result.mathAborted)
    }

    /// Scans the whole text. A `%%` or a frontmatter that is open at the end of the text is plain text: scan
    /// again with it switched off, until nothing is open at the end.
    private mutating func fullPass() {
        lines = Self.geometry(of: units[...]).map { Line(length: $0.length, contentLength: $0.content) }
        rebuildStarts()
        overrides = Overrides()
        pending = nil
        staleLines = []
        mathAbortSeen = false
        labelCounts = [:]
        references = []
        while true {
            var state = BlockState()
            var unclosed: [Int]?
            var mathOpener: Int?
            var unclosedMath = Set<Int>()
            for i in lines.indices {
                let result = scan(line: i, from: state)
                state = result.state
                if !state.comment {
                    unclosed = nil
                } else if let marker = result.openComment {
                    unclosed = [i, marker]
                }
                if result.mathAborted, let opener = mathOpener { unclosedMath.insert(opener) }
                if result.insideMath {
                    if state.mathDepth == nil { mathOpener = nil }
                } else {
                    mathOpener = state.mathDepth == nil ? nil : i
                }
            }
            if state.mathDepth != nil, let opener = mathOpener { unclosedMath.insert(opener) }
            if !unclosedMath.isEmpty {
                overrides.ignoredMath.formUnion(unclosedMath)
            } else if state.comment, let marker = unclosed {
                overrides.ignoredMarkers.insert(marker)
            } else if state.frontmatter {
                overrides.noFrontmatter = true
            } else {
                resolveReferences()
                mathAbortSeen = false
                return
            }
        }
    }

    // MARK: Link reference definitions

    /// A reference `[label]` is a link only when a definition `[label]: /url` is somewhere in the note, so the
    /// lines that look a label up are scanned again once the definitions are known (the other lines do not
    /// change). A later edit that adds or removes a label does not start a full pass: only the lines that looked
    /// the label up are stale, see `settleLabels` and `rescanStale`.
    private mutating func resolveReferences() {
        references = Set(labelCounts.keys)
        guard !references.isEmpty else { return }
        for i in lines.indices where lines[i].candidates.contains(where: references.contains) {
            _ = scan(line: i, from: lines[i].startState)
        }
    }

    private mutating func countLabels(removing old: [String], adding new: [String]) {
        for key in old {
            if let count = labelCounts[key], count > 1 { labelCounts[key] = count - 1 } else { labelCounts[key] = nil }
        }
        for key in new { labelCounts[key, default: 0] += 1 }
    }

    /// The set of defined labels changed since the lines were scanned: the lines that looked up a label that
    /// appeared or went away are stale (the others cannot change), see `rescanStale`.
    private mutating func settleLabels() {
        let current = Set(labelCounts.keys)
        guard current != references else { return }
        let changed = current.symmetricDifference(references)
        references = current
        var stale = Set(staleLines)
        for i in lines.indices where lines[i].candidates.contains(where: changed.contains) { stale.insert(i) }
        staleLines = stale.sorted()
    }

    /// Scans again every stale line. Returns the lines from the first to the last one that was scanned.
    private mutating func rescanAllStale() -> Range<Int>? {
        let chosen = staleLines
        staleLines = []
        for i in chosen { _ = scan(line: i, from: lines[i].startState) }
        guard let low = chosen.first, let high = chosen.last else { return nil }
        return low..<(high + 1)
    }

    /// Stale lines this close to a run of lines (at most this many lines in between) are scanned with it: a
    /// few lines more cost less than one update for each.
    private static let staleGap = 8

    /// Scans again one contiguous range of lines that holds stale lines, at most `limit` lines beyond `region`:
    /// the stale lines in `region` and next to it, or (without a region) from the first stale line on. Lines
    /// of the region are scanned already, except those that are stale. Returns the range, nil when there is none.
    private mutating func rescanStale(around region: Range<Int>?, limit: Int?) -> Range<Int>? {
        guard !staleLines.isEmpty else { return nil }
        var low: Int
        var high: Int
        if let region, !region.isEmpty {
            low = region.lowerBound
            high = region.upperBound - 1
        } else {
            low = staleLines[0]
            high = low
        }
        let base = (low, high)
        func fits(_ a: Int, _ b: Int) -> Bool { limit.map { (b - a + 1) - (base.1 - base.0 + 1) <= $0 } ?? true }
        var up = firstStale(after: high)
        while up < staleLines.count, staleLines[up] - high <= Self.staleGap + 1, fits(low, staleLines[up]) {
            high = staleLines[up]
            up += 1
        }
        var down = firstStale(after: base.0 - 1) - 1
        while down >= 0, low - staleLines[down] <= Self.staleGap + 1, fits(staleLines[down], high) {
            low = staleLines[down]
            down -= 1
        }
        let stale = Set(staleLines[firstStale(after: low - 1)..<firstStale(after: high)])
        let scanned = region ?? 0..<0
        guard !stale.isEmpty else { return nil }
        for i in low...high where !scanned.contains(i) || stale.contains(i) {
            _ = scan(line: i, from: lines[i].startState)
        }
        staleLines.removeAll { low <= $0 && $0 <= high }
        return low..<(high + 1)
    }

    /// The index in `staleLines` of the first line after `line`.
    private func firstStale(after line: Int) -> Int {
        var (low, high) = (0, staleLines.count)
        while low < high {
            let middle = (low + high) / 2
            if staleLines[middle] <= line { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// The lines `range` are replaced by `count` lines: stale lines in it go (they are scanned as part of the
    /// edit), the ones after it move.
    private mutating func shiftStale(replacing range: ClosedRange<Int>, with count: Int) {
        guard !staleLines.isEmpty else { return }
        let delta = count - range.count
        staleLines = staleLines.compactMap { line in
            if line < range.lowerBound { return line }
            return line > range.upperBound ? line + delta : nil
        }
    }

    // MARK: Geometry

    private static func geometry(of units: ArraySlice<UInt16>) -> [(length: Int, content: Int)] {
        var result: [(length: Int, content: Int)] = []
        var lineStart = units.startIndex
        var i = lineStart
        while i < units.endIndex {
            let unit = units[i]
            if unit == 0x0A || unit == 0x0D {
                let terminator = unit == 0x0D && i + 1 < units.endIndex && units[i + 1] == 0x0A ? 2 : 1
                result.append((i - lineStart + terminator, i - lineStart))
                i += terminator
                lineStart = i
            } else {
                i += 1
            }
        }
        if lineStart < units.endIndex { result.append((units.endIndex - lineStart, units.endIndex - lineStart)) }
        return result
    }

    private mutating func rebuildStarts() {
        starts.removeAll(keepingCapacity: true)
        var offset = 0
        for line in lines {
            starts.append(offset)
            offset += line.length
        }
    }

    /// The line that contains the UTF-16 offset `position` (the last line for the end of the text).
    private func lineIndex(at position: Int) -> Int {
        var lo = 0
        var hi = lines.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= position { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    private func absoluteTokens(of range: Range<Int>) -> [Token] {
        var result: [Token] = []
        for i in range {
            let base = starts[i]
            for token in lines[i].tokens {
                result.append(
                    Token(kind: token.kind, range: (token.range.lowerBound + base)..<(token.range.upperBound + base)))
            }
        }
        return result
    }
}

/// A fenced code block found by ``MarkdownTokenizer/codeBlockExtent(containingLineAt:)``.
public struct CodeBlockExtent: Sendable, Equatable {
    /// The first word of the info string of the opening fence (the `codeLanguage` token), nil without one.
    public var language: Range<Int>?
    /// Whole lines from the opening fence to the closing fence (or the end of the block), UTF-16 offsets.
    public var lines: Range<Int>
}
