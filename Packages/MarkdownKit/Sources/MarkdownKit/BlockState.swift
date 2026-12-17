// swiftlint:disable identifier_name
// Index arithmetic over scalar arrays reads best with short names.

import Foundation

/// A token in scalar indices of one line. `hi == toLineEnd` means "up to and including the line terminator".
struct RawToken {
    var kind: TokenKind
    var lo: Int
    var hi: Int
}

let toLineEnd = Int.max

/// An open container block: a blockquote or a list item.
struct Container: Equatable, Sendable {
    var isQuote: Bool
    /// Width of the marker and the spaces after it of a list item: the content starts this many columns after the
    /// place where the item's own container (the quote or item around it) starts its content. It is relative, so
    /// the next line finds it behind quote markers of another width (`> > 1. a` and `>> b`).
    var content = 0
    var isCallout = false
}

struct Fence: Equatable, Sendable {
    var char: Unicode.Scalar
    var length: Int
    /// Number of open containers when the fence started.
    var depth: Int
}

/// Everything the scanner carries from one line to the next. A line is a pure function of its text, this
/// state, the text of the next line (tables, block IDs) and the `Overrides`; when the state after a line is
/// equal to the one stored before, the lines that follow keep their tokens.
struct BlockState: Equatable, Sendable {
    var stack: [Container] = []
    var fence: Fence?
    /// Number of open containers when a display math block `$$` started, nil outside one.
    var mathDepth: Int?
    var frontmatter = false
    var comment = false
    /// Number of open containers when an HTML comment block `<!-- … -->` (HTML block type 2) started, nil outside
    /// one. The block ends with the line that has `-->`, with its container, or with the document.
    var htmlCommentDepth: Int?
    /// The previous line was paragraph text (it cannot be followed by indented code).
    var paragraph = false
    /// The previous line is plain paragraph text (not a table row, a heading, `${toc}`...): an underline of `=` or
    /// `-` on the next line makes it a setext heading.
    var openText = false
    /// Inside the body of a table.
    var table = false
    /// The previous line is a table header with this many cells, waiting for its delimiter row.
    var headerCells = 0
    /// The previous line is a link reference definition that the next line may continue.
    var definition = DefinitionStage.none
}

/// What the line after a link reference definition may add to it (`[foo]:` / `/url` / `"title"`).
enum DefinitionStage: Equatable, Sendable {
    case none
    /// `[label]:` ended its line: the destination is on this line.
    case destination
    /// The definition is complete without a title: a line that is only a title adds it.
    case title
}

/// Decisions that depend on the end of the document and so cannot be local: a `%%` that is never closed is
/// plain text (docs/02), and so is a frontmatter that is never closed. They are found by a full pass.
struct Overrides: Equatable, Sendable {
    var ignoredMarkers = Set<[Int]>()
    var noFrontmatter = false
    /// Lines of a `$$` that opens a display math block that is never closed (plain text, docs/02).
    var ignoredMath = Set<Int>()

    var isEmpty: Bool { ignoredMarkers.isEmpty && !noFrontmatter && ignoredMath.isEmpty }
}

enum LineKind {
    case blank
    case frontmatter
    case code
    case math
    case comment
    /// A line of an HTML comment block `<!-- … -->` (tokens `.comment`, nothing else is read in it).
    case htmlComment
    case heading
    /// The last line of a setext heading: the text above an underline.
    case setextHeading
    /// The `===` or `---` line below a setext heading.
    case setextUnderline
    /// A link reference definition or the first line of a footnote.
    case definition
    /// The destination or the title of a definition on a line after `[label]:` (`DefinitionStage`).
    case definitionPart
    case thematic
    case tableHeader
    case tableDelimiter
    case tableRow
    case text
}

struct LineScan {
    var tokens: [RawToken] = []
    var kind = LineKind.text
    /// A new container (quote, list item) started on this line.
    var openedContainer = false
    /// The line continues all containers that were open.
    var matchedAll = true
    /// Scalar index of the `%%` that opened the comment that is still open at the end of the line.
    var openComment: Int?
    /// The line is inside a fenced code block that was opened on an earlier line.
    var insideFence = false
    /// The line is a line of a display math block that was opened on an earlier line.
    var insideMath = false
    /// The container of an open display math block ended before the block was closed.
    var mathAborted = false
    /// How many of the containers that were open before this line it continues.
    var matched = 0
    /// 1 or 2 for a `.setextUnderline` line.
    var setextLevel = 0
    /// The keys of the link reference definitions and footnotes defined on this line (`LinkReferences`).
    var defined: [String] = []
    /// The keys of the references in this line that were looked up (found or not).
    var candidates: [String] = []
}

// MARK: Scalar helpers

struct Cursor {
    var index = 0
    var column = 0
}

func step(_ s: Scalars, _ cursor: Cursor) -> Cursor {
    Cursor(index: cursor.index + 1, column: cursor.column + (s[cursor.index] == "\t" ? 4 - cursor.column % 4 : 1))
}

func skipSpaces(_ s: Scalars, _ cursor: Cursor) -> Cursor {
    var result = cursor
    while result.index < s.count, isSpace(s[result.index]) { result = step(s, result) }
    return result
}

func move(_ s: Scalars, _ cursor: Cursor, toColumn target: Int) -> Cursor {
    var result = cursor
    while result.index < s.count, isSpace(s[result.index]), result.column < target { result = step(s, result) }
    return result
}

func fenceRun(_ s: Scalars, from: Int) -> (char: Unicode.Scalar, length: Int)? {
    guard from < s.count, s[from] == "`" || s[from] == "~" else { return nil }
    var n = 0
    while from + n < s.count, s[from + n] == s[from] { n += 1 }
    return n >= 3 ? (s[from], n) : nil
}

func opensFence(_ s: Scalars, from: Int) -> (char: Unicode.Scalar, length: Int)? {
    guard let run = fenceRun(s, from: from) else { return nil }
    // The info string of a backtick fence cannot contain backticks (otherwise it is inline code).
    if run.char == "`", s[(from + run.length)...].contains("`") { return nil }
    return run
}

func closesFence(_ s: Scalars, from: Int, _ open: (char: Unicode.Scalar, length: Int)) -> Bool {
    guard let run = fenceRun(s, from: from), run.char == open.char, run.length >= open.length else { return false }
    return s[(from + run.length)...].allSatisfy(isSpace)
}

/// End of a list marker (`-`, `*`, `+`, or up to nine digits and a `.` or `)`) starting at `from`.
func scanBulletEnd(_ s: Scalars, from: Int) -> Int? {
    var i = from
    if i < s.count, s[i] == "-" || s[i] == "*" || s[i] == "+" { return i + 1 }
    while i < s.count, i - from < 9, isASCIIDigit(s[i]) { i += 1 }
    guard i > from, i < s.count, s[i] == "." || s[i] == ")" else { return nil }
    return i + 1
}

/// The number of an ordered list marker `s[from..<end]` (`12.`), nil for a bullet.
func orderedNumber(_ s: Scalars, from: Int, end: Int) -> Int? {
    guard end - from >= 2, isASCIIDigit(s[from]) else { return nil }
    return s[from..<(end - 1)].reduce(0) { $0 * 10 + Int($1.value - 48) }
}

/// `---`, `***` or `___` (three or more, spaces allowed between) and nothing else on the line.
func isThematicBreak(_ s: Scalars, from: Int) -> Bool {
    thematicBreakScan(s, from: from).isBreak
}

/// Result of a thematic break scan. When it is not a break, `failedAt` is the index where the scan stopped (or
/// `s.count`): a scan from a later start with the same marker character, not past that index, fails the same way.
func thematicBreakScan(_ s: Scalars, from: Int) -> (isBreak: Bool, failedAt: Int) {
    guard from < s.count, s[from] == "-" || s[from] == "*" || s[from] == "_" else { return (false, from) }
    var count = 0
    var i = from
    while i < s.count {
        let c = s[i]
        if c == s[from] {
            count += 1
        } else if !isSpace(c) {
            return (false, i)
        }
        i += 1
    }
    return (count >= 3, s.count)
}

/// Positions of `%%` outside inline code (code spans of any backtick count) and not escaped.
func commentMarkers(_ s: Scalars, _ spans: CodeSpans) -> [Int] {
    var result: [Int] = []
    var i = 0
    while i < s.count {
        if s[i] == "\\" {
            // An escaped character (`\``, `\%`) is plain text, as in the inline scanner.
            i += i + 1 < s.count && isASCIIPunctuation(s[i + 1]) ? 2 : 1
        } else if s[i] == "`" {
            i = spans.end(s, at: i, s.count) ?? i + runLength(s, i, s.count)
        } else if s[i] == "%", i + 1 < s.count, s[i + 1] == "%" {
            result.append(i)
            i += 2
        } else {
            i += 1
        }
    }
    return result
}

func runLength(_ s: Scalars, _ i: Int, _ hi: Int) -> Int {
    var n = 0
    while i + n < hi, s[i + n] == s[i] { n += 1 }
    return n
}

/// Code spans of a line: the maximal backtick runs by length, so that finding the end of a span is a binary search
/// and not another scan of the line (a line of many unmatched runs of different lengths stays linear).
struct CodeSpans {
    private var runs: [Int: [Int]] = [:]

    init(_ s: Scalars) {
        var i = 0
        while i < s.count {
            if s[i] == "`" {
                let n = runLength(s, i, s.count)
                runs[n, default: []].append(i)
                i += n
            } else {
                i += 1
            }
        }
    }

    /// End (exclusive) of the code span opened by the backtick run at `i`, or nil when it is not closed before
    /// `hi`. The opener is the rest of its run from `i` on (a run after an escaped backtick starts inside).
    func end(_ s: Scalars, at i: Int, _ hi: Int) -> Int? {
        let n = runLength(s, i, hi)
        guard let starts = runs[n] else { return nil }
        var low = 0
        var high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] >= i + n { high = mid } else { low = mid + 1 }
        }
        guard low < starts.count, starts[low] + n <= hi else { return nil }
        return starts[low] + n
    }
}

/// The scalars of a line where tags, dates and priorities must not be recognized. Most lines protect nothing, so
/// the flags are allocated at the first one.
struct ScanMask {
    private var bits: [Bool] = []

    subscript(index: Int) -> Bool { bits.isEmpty ? false : bits[index] }

    mutating func protect(_ lo: Int, _ hi: Int, count: Int) {
        guard lo < hi else { return }
        if bits.isEmpty { bits = [Bool](repeating: false, count: count) }
        for i in lo..<hi { bits[i] = true }
    }

    func isSet(in range: Range<Int>) -> Bool { bits.isEmpty ? false : bits[range].contains(true) }
}

/// Positions of unescaped `|` in `s[from...]`.
func unescapedPipes(_ s: Scalars, from: Int) -> [Int] {
    var result: [Int] = []
    var i = from
    while i < s.count {
        if s[i] == "\\" {
            i += 2
        } else {
            if s[i] == "|" { result.append(i) }
            i += 1
        }
    }
    return result
}

/// The cell texts of a table row as scalar ranges (leading and trailing `|` are optional), nil without a pipe.
func tableCells(_ s: Scalars, from: Int) -> [Range<Int>]? {
    let pipes = unescapedPipes(s, from: from)
    guard !pipes.isEmpty else { return nil }
    let bounds = [from - 1] + pipes + [s.count]
    var cells: [Range<Int>] = []
    for k in 0..<(bounds.count - 1) {
        var lo = bounds[k] + 1
        var hi = bounds[k + 1]
        while lo < hi, isSpace(s[lo]) { lo += 1 }
        while hi > lo, isSpace(s[hi - 1]) { hi -= 1 }
        let edge = k == 0 || k == bounds.count - 2
        if lo == hi, edge { continue }
        cells.append(lo..<hi)
    }
    return cells.isEmpty ? nil : cells
}

/// Number of cells in a table row, nil without any pipe.
func tableCellCount(_ s: Scalars, from: Int) -> Int? {
    // Counts what `tableCells` would return without building the arrays: most lines have no pipe at all.
    var pipes = 0
    var firstPipe = -1
    var lastPipe = -1
    var i = from
    while i < s.count {
        if s[i] == "\\" {
            i += 2
        } else {
            if s[i] == "|" {
                if pipes == 0 { firstPipe = i }
                lastPipe = i
                pipes += 1
            }
            i += 1
        }
    }
    guard pipes > 0 else { return nil }
    // The cells are the stretches between the pipes, the line start and the line end; the outer two are dropped
    // when they hold only spaces.
    var cells = pipes + 1
    var lo = from
    while lo < firstPipe, isSpace(s[lo]) { lo += 1 }
    if lo == firstPipe { cells -= 1 }
    var hi = s.count
    while hi > lastPipe + 1, isSpace(s[hi - 1]) { hi -= 1 }
    if hi == lastPipe + 1 { cells -= 1 }
    // A line with a single pipe and nothing else has one empty stretch on each side, both dropped.
    return cells > 0 ? cells : nil
}

/// Number of cells when `s[from...]` is a table delimiter row (`| --- | :-: |`), else nil.
func delimiterCellCount(_ s: Scalars, from: Int) -> Int? {
    guard let cells = tableCells(s, from: from) else { return nil }
    for cell in cells {
        var k = cell.lowerBound
        if k < cell.upperBound, s[k] == ":" { k += 1 }
        let dashStart = k
        while k < cell.upperBound, s[k] == "-" { k += 1 }
        guard k > dashStart else { return nil }
        if k < cell.upperBound, s[k] == ":" { k += 1 }
        guard k == cell.upperBound else { return nil }
    }
    return cells.count
}

// swiftlint:enable identifier_name
