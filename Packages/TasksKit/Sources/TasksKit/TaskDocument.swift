import Foundation

extension TaskItem {
    /// Finds all tasks in a note: list items with a checkbox, including those in blockquotes and callouts, but not
    /// in fenced or indented code blocks or `%% %%` comments. Sets the structure: subtasks (`parentIndex`,
    /// subtask counts) and `attachedText`.
    ///
    /// Blocks are recognized by a small CommonMark subset (see `DocumentScan`), the same as `MarkdownKit` uses for
    /// the editor (`$$` display math blocks and multi-line `<!-- -->` HTML blocks are skipped like code). Not
    /// supported: other HTML blocks, and a task that is not the first thing in its list item (`- - [ ] a`).
    public static func parseAll(in text: String) -> [TaskItem] { parseAllWithLabels(in: text).tasks }

    /// `parseAll` and the link labels the note defines (`ReferenceLabels`).
    static func parseAllWithLabels(in text: String) -> (tasks: [TaskItem], labels: ReferenceLabels) {
        let scan = scanDocument(splitLines(text))
        return (scan.tasks, scan.definedLabels)
    }

    /// The finished scan of the lines of a note: its tasks, labels and the last line of every task's list item.
    static func scanDocument(_ lines: [SourceLine]) -> DocumentScan {
        let markers = lines.map { commentMarkers($0.content) }
        // A `%%` that is never closed is plain text (docs/02): ignore the last opener and scan again.
        // The same holds for a `$$` block that is never closed.
        var ignored = Set<[Int]>()
        var ignoredMath = Set<Int>()
        var references = ReferenceContext()
        while true {
            var scan = DocumentScan(
                lines: lines, markers: markers, ignored: ignored, ignoredMath: ignoredMath, references: references)
            scan.run()
            if !scan.unclosedMath.isEmpty {
                ignoredMath.formUnion(scan.unclosedMath)
            } else if let unclosed = scan.unclosedOpener {
                ignored.insert(unclosed)
            } else if references.labels != scan.definedLabels, scan.tasks.contains(where: mayHaveReference) {
                // A reference link is a link only when its label is defined anywhere in the note (see
                // `ReferenceLabels`): the lines are read again, once, with the labels the first pass found.
                references.labels = scan.definedLabels
            } else {
                return scan
            }
        }
    }

    /// Whether the text of the task has a bracket that may open a reference link.
    private static func mayHaveReference(_ task: TaskItem) -> Bool {
        task.source.unicodeScalars.reduce(0) { $0 + ($1 == "[" ? 1 : 0) } > 1
    }
}

struct SourceLine {
    var content: Scalars
    var ending: String
}

/// Splits on `\n`, `\r\n` and `\r`. `"\r\n"` is one Character in Swift, so this works on scalars.
func splitLines(_ text: String) -> [SourceLine] {
    var lines: [SourceLine] = []
    var current = Scalars()
    var iterator = text.unicodeScalars.makeIterator()
    var pending = iterator.next()
    while let scalar = pending {
        pending = iterator.next()
        if scalar == "\n" {
            lines.append(SourceLine(content: current, ending: "\n"))
            current = []
        } else if scalar == "\r" {
            if pending == "\n" {
                pending = iterator.next()
                lines.append(SourceLine(content: current, ending: "\r\n"))
            } else {
                lines.append(SourceLine(content: current, ending: "\r"))
            }
            current = []
        } else {
            current.append(scalar)
        }
    }
    if !current.isEmpty { lines.append(SourceLine(content: current, ending: "")) }
    return lines
}

private func fenceRun(_ s: Scalars, from: Int) -> (char: Unicode.Scalar, length: Int)? {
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

private func closesFence(_ s: Scalars, from: Int, _ open: (char: Unicode.Scalar, length: Int)) -> Bool {
    guard let run = fenceRun(s, from: from), run.char == open.char, run.length >= open.length else { return false }
    return s[(from + run.length)...].allSatisfy(isSpace)
}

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

/// A `$$` at `i` (not followed by another `$`) that opens a display math block: whether the block is closed on the
/// same line (`$$x$$`), nil when the line is not the start of a block (text after a closing `$$` makes it inline
/// math). Mirrors `MarkdownKit`.
func mathOpening(_ s: Scalars, at i: Int) -> Bool? {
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

private func closesMath(_ s: Scalars, from: Int) -> Bool {
    var j = from
    while j + 1 < s.count {
        if s[j] == "$", s[j + 1] == "$" { return true }
        j += 1
    }
    return false
}

/// Container blocks (blockquote, list item) are kept on a stack, as in CommonMark: every line first has to match
/// the open containers from the outside in; the unmatched ones end, then new ones may start. Leaf blocks are
/// fenced code (which ends together with its container), indented code, comments and paragraphs.
struct DocumentScan {
    struct Container {
        var isQuote: Bool
        /// Width of the marker and the spaces after it of a list item (relative to where the content of the
        /// container around it starts, as in `MarkdownKit`).
        var content = 0
        /// Index in `tasks` when the list item is a task.
        var task: Int?
        /// Index in `items` for the outermost list item of the note.
        var item: Int?
    }

    let lines: [SourceLine]
    /// The `%%` of every line; a line that opens a callout gets its own (without its marker), see `process`.
    var markers: [[Int]]
    let ignored: Set<[Int]>
    let ignoredMath: Set<Int>
    var tasks: [TaskItem] = []
    /// The list items and headings outside every other list and quote (the record of a habit is read from them).
    var items: [ScannedItem] = []
    var headings: [ScannedHeading] = []
    /// The first line of the paragraph that a setext underline would make a heading.
    var paragraphStart: Int?
    /// The last non-blank line of the list item of every task (in the order of `tasks`): its subtasks, nested lines
    /// and lazy continuation lines end there.
    var lastLines: [Int] = []
    /// The lines after which a `%%` comment, a `$$` block or an HTML comment is still open.
    var openAfter = Set<Int>()
    var unclosedOpener: [Int]?
    /// The link labels that the definitions of the note define (see `ReferenceLabels`).
    var definedLabels = ReferenceLabels()
    let references: ReferenceContext
    /// Lines of a `$$` that opens a display math block that does not get closed.
    var unclosedMath = Set<Int>()

    var stack: [Container] = []
    private struct Fence {
        var char: Unicode.Scalar
        var length: Int
        /// Number of open containers when the fence started.
        var depth: Int
    }

    private var fence: Fence?
    /// Number of open containers when a `$$` block started, and its first line.
    private var mathDepth: Int?
    private var mathOpener: Int?
    /// Number of open containers when a multi-line `<!-- -->` HTML block started, nil outside one.
    private var htmlCommentDepth: Int?
    private var inComment = false
    private var opener: [Int]?
    var previousParagraph = false
    /// What the next line may add to the definition that this line is (`PendingDefinition`).
    var pendingDefinition = PendingDefinition.closed
    /// The previous line is plain paragraph text (not a task, a table line, a heading, `${toc}`...): an underline
    /// of `=` or `-` below it makes a setext heading.
    private var plainText = false
    /// Inside the body of a table, and the number of cells of a header that waits for its delimiter row.
    private var inTable = false
    private var headerCells = 0

    init(
        lines: [SourceLine], markers: [[Int]], ignored: Set<[Int]>, ignoredMath: Set<Int>,
        references: ReferenceContext
    ) {
        self.references = references
        self.lines = lines
        self.markers = markers
        self.ignored = ignored
        self.ignoredMath = ignoredMath
    }

    mutating func run() {
        for number in lines.indices.dropFirst(frontmatterLength(of: lines)) {
            process(number)
            if inComment || mathDepth != nil || htmlCommentDepth != nil { openAfter.insert(number) }
            guard lines[number].content.contains(where: { !isSpace($0) }) else { continue }
            for container in stack { if let task = container.task { lastLines[task] = number } }
            if let item = stack.first?.item { items[item].end = number + 1 }
        }
        if mathDepth != nil, let opener = mathOpener { unclosedMath.insert(opener) }
        unclosedOpener = inComment ? opener : nil
    }

    private mutating func process(_ number: Int) {
        let s = lines[number].content
        var cursor = Cursor()
        let pendingText = plainText
        forgetParagraph(unless: pendingText)
        let pendingHeader = headerCells
        let pendingPart = pendingDefinition
        pendingDefinition = .closed
        plainText = false
        headerCells = 0
        let openCount = stack.count
        let matched = matchContainers(s, &cursor)
        if pendingPart != .closed, matched == openCount, continuesDefinition(number, cursor, pendingPart) { return }

        // 2. Inside fenced code: the fence ends with its container or with a closing fence.
        if continuesFence(number, cursor, matched: matched) { return }
        if continuesVerbatimBlock(number, cursor, matched: matched) { return }

        if handlesLazyLine(number, cursor, matched: matched, of: openCount) { return }
        if matched < openCount { inTable = false }
        stack.removeLast(stack.count - matched)

        // 3. Comments: a line that starts inside one is not parsed as markdown.
        if inComment {
            inTable = false
            toggleComments(number)
            return
        }

        // 4. New containers.
        var itemBullet: Int?
        var lists = 0
        var opened = false
        while true {
            let next = skipSpaces(s, cursor)
            guard next.index < s.count, next.column - cursor.column < 4, !isThematicBreak(s, from: next.index) else {
                break
            }
            if s[next.index] == ">" {
                opened = true
                stack.append(Container(isQuote: true))
                previousParagraph = false
                cursor = step(s, next)
                if cursor.index < s.count, isSpace(s[cursor.index]) { cursor = step(s, cursor) }
                // A quote that opens here and starts with `[!name]{…}` is a callout: its marker is no text, so the
                // comments and the code spans of the line are looked for without it.
                if let end = calloutMarkerEnd(s, from: cursor.index) {
                    markers[number] = commentMarkers(s, skipping: cursor.index..<end)
                }
            } else if let end = scanBulletEnd(s, from: next.index), end == s.count || isSpace(s[end]) {
                let bulletEnd = next.column + end - next.index
                let gap = skipSpaces(s, Cursor(index: end, column: bulletEnd))
                let blankRest = gap.index >= s.count
                let onLine = itemBullet != nil
                let allMatched = matched == openCount
                if cannotInterrupt(s, next.index..<end, blankRest: blankRest, bulletOnLine: onLine, all: allMatched) {
                    break
                }
                let spaces = gap.column - bulletEnd
                let content = blankRest || spaces == 0 || spaces > 4 ? bulletEnd + 1 : bulletEnd + spaces
                stack.append(Container(isQuote: false, content: content - cursor.column))
                itemBullet = next.index
                outlineItem(number, textStart: gap.index, isCode: spaces > 4)
                lists += 1
                opened = true
                cursor = move(s, Cursor(index: end, column: bulletEnd), toColumn: content)
                previousParagraph = false
            } else {
                break
            }
        }

        // 5. Leaf blocks.
        let first = skipSpaces(s, cursor)
        let indent = first.column - cursor.column
        if isBlankOrCode(number, first, indent: indent, depth: stack.count) { return }
        let line = LeafContext(matchedAll: matched == openCount && !opened, indent: indent, first: first)
        if endsParagraph(number, line, pendingText: pendingText, pendingHeader: pendingHeader) { return }
        toggleComments(number)
        let text = TextContext(
            from: cursor.index, textAt: first.index, indented: indent >= 4, lists: lists,
            inTableBody: inTable && line.matchedAll)
        finishTextLine(number, itemBullet: itemBullet, text)
    }

    /// A blank line, indented code, an opening fence or an opening `$$`: the lines that are no paragraph text.
    /// Returns whether the line is one of them (and has been processed).
    private mutating func isBlankOrCode(_ number: Int, _ first: Cursor, indent: Int, depth: Int) -> Bool {
        let s = lines[number].content
        if first.index >= s.count {
            previousParagraph = false
            inTable = false
        } else if indent >= 4, !previousParagraph {
            inTable = false
            attach(number)
        } else if indent < 4, let opened = opensFence(s, from: first.index) {
            fence = Fence(char: opened.char, length: opened.length, depth: depth)
            inTable = false
            attach(number)
            previousParagraph = false
        } else {
            return indent < 4 && (opensMath(number, at: first.index) || opensHTMLComment(number, at: first.index))
        }
        return true
    }

    /// What the leaf stage knows about the line: it continues all the containers and opens none, how far it is
    /// indented and where its text starts.
    private struct LeafContext {
        var matchedAll: Bool
        var indent: Int
        var first: Cursor
    }

    /// The lines that are not paragraph text: the delimiter row of a table, a setext underline and a thematic
    /// break (they are skipped like the lines of `MarkdownKit`, which do not read `%%` in them). Returns whether
    /// the line is one of them.
    private mutating func endsParagraph(
        _ number: Int, _ line: LeafContext, pendingText: Bool, pendingHeader: Int
    ) -> Bool {
        let s = lines[number].content
        let i = line.first.index
        if line.matchedAll, pendingHeader > 0, delimiterCellCount(s, from: i) == pendingHeader {
            inTable = true
            previousParagraph = true
        } else if line.indent < 4, line.matchedAll, pendingText, isSetextUnderline(s, at: i) {
            inTable = false
            previousParagraph = false
            outlineSetextHeading(number, level: s[i] == "=" ? 1 : 2)
        } else if line.indent < 4, isThematicBreak(s, from: i) {
            inTable = false
            previousParagraph = false
        } else {
            return false
        }
        attach(number)
        return true
    }

    /// An empty item and an ordered one that does not start with 1 cannot interrupt a paragraph that the line
    /// continues. `bullet` is the range of the marker.
    private func cannotInterrupt(
        _ s: Scalars, _ bullet: Range<Int>, blankRest: Bool, bulletOnLine: Bool, all matchedAll: Bool
    ) -> Bool {
        guard previousParagraph, !bulletOnLine, matchedAll else { return false }
        return blankRest || orderedNumber(s, from: bullet.lowerBound, end: bullet.upperBound).map { $0 != 1 } ?? false
    }

    /// A lazy continuation line is text of the paragraph before it that does not continue all open containers and
    /// starts no block: the containers stay open and the line belongs to the nearest task. Returns whether the line
    /// is one (and has been processed).
    private mutating func handlesLazyLine(_ number: Int, _ cursor: Cursor, matched: Int, of openCount: Int) -> Bool {
        let s = lines[number].content
        guard matched < openCount, previousParagraph, !inTable, !inComment, continuesParagraphLazily(s, cursor, number)
        else {
            return false
        }
        let first = skipSpaces(s, cursor)
        toggleComments(number)
        let text = TextContext(
            from: cursor.index, textAt: first.index, indented: first.column - cursor.column >= 4, lists: 0,
            inTableBody: false, lazy: true)
        finishTextLine(number, itemBullet: nil, text)
        return true
    }

    /// Whether a line that does not continue all open containers is a lazy continuation line (see `MarkdownKit`):
    /// plain text, so it starts no block (a list item does start one here, however empty or numbered).
    private func continuesParagraphLazily(_ s: Scalars, _ cursor: Cursor, _ number: Int) -> Bool {
        let first = skipSpaces(s, cursor)
        guard first.index < s.count else { return false }
        if first.column - cursor.column >= 4 { return true }
        let i = first.index
        if s[i] == ">" || isThematicBreak(s, from: i) || isHeading(s, at: i) || opensFence(s, from: i) != nil {
            return false
        }
        if let end = scanBulletEnd(s, from: i), end == s.count || isSpace(s[end]) { return false }
        if !ignoredMath.contains(number), mathOpening(s, at: i) != nil { return false }
        if startsHTMLComment(s, at: i) { return false }
        return !isFootnoteDefinition(s, i)
    }

    /// Inside fenced code: the fence ends with its container or with a closing fence. Returns whether the line
    /// belongs to the fence.
    private mutating func continuesFence(_ number: Int, _ cursor: Cursor, matched: Int) -> Bool {
        guard let open = fence else { return false }
        if matched < open.depth {
            fence = nil
            return false
        }
        let s = lines[number].content
        let next = skipSpaces(s, cursor)
        if next.column - cursor.column < 4, closesFence(s, from: next.index, (open.char, open.length)) {
            fence = nil
        }
        attach(number)
        previousParagraph = false
        return true
    }

    /// Inside a display math block: it ends with a `$$` or with its container (then it was never closed). Returns
    /// whether the line belongs to the block.
    private mutating func continuesMath(_ number: Int, matched: Int, from: Int) -> Bool {
        guard let depth = mathDepth else { return false }
        if matched < depth {
            mathDepth = nil
            if let opener = mathOpener { unclosedMath.insert(opener) }
            mathOpener = nil
            return false
        }
        if closesMath(lines[number].content, from: from) {
            mathDepth = nil
            mathOpener = nil
        }
        attach(number)
        previousParagraph = false
        return true
    }

    /// A line that opens a display math block (or is one on its own); it is skipped like code.
    private mutating func opensMath(_ number: Int, at index: Int) -> Bool {
        guard !ignoredMath.contains(number), let closed = mathOpening(lines[number].content, at: index) else {
            return false
        }
        if !closed {
            mathDepth = stack.count
            mathOpener = number
        }
        inTable = false
        attach(number)
        previousParagraph = false
        return true
    }

    /// Inside a display math block or an HTML comment block (skipped like code).
    private mutating func continuesVerbatimBlock(_ number: Int, _ cursor: Cursor, matched: Int) -> Bool {
        continuesMath(number, matched: matched, from: cursor.index)
            || continuesHTMLComment(number, cursor, matched: matched)
    }

    /// Inside a `<!-- -->` HTML block: it ends with the line that has `-->` or with its container. Returns whether
    /// the line belongs to the block.
    private mutating func continuesHTMLComment(_ number: Int, _ cursor: Cursor, matched: Int) -> Bool {
        guard let depth = htmlCommentDepth else { return false }
        if matched < depth {
            htmlCommentDepth = nil
            return false
        }
        if closesHTMLComment(lines[number].content, from: cursor.index) { htmlCommentDepth = nil }
        attach(number)
        previousParagraph = false
        return true
    }

    /// A line that starts an HTML comment block; it is skipped like code.
    private mutating func opensHTMLComment(_ number: Int, at index: Int) -> Bool {
        let s = lines[number].content
        guard startsHTMLComment(s, at: index) else { return false }
        if !closesHTMLComment(s, from: index) { htmlCommentDepth = stack.count }
        inTable = false
        attach(number)
        previousParagraph = false
        return true
    }

    /// Processes the `%%` markers of the line; `openCommentColumn` is the offset of a comment still open at its end.
    private mutating func toggleComments(_ number: Int) {
        var column: Int?
        for position in markers[number] where !ignored.contains([number, position]) {
            inComment.toggle()
            if inComment { opener = [number, position] }
            column = inComment ? position : nil
        }
        openCommentColumn = column
    }

    private var openCommentColumn: Int?

    /// Where the text of a line starts and what is known about it for a table.
    private struct TextContext {
        var from: Int
        /// Where the text starts, behind the markers and the indentation.
        var textAt: Int
        /// The text is indented by 4 or more columns: a continuation of the paragraph, it starts no heading.
        var indented: Bool
        /// The list items that the line opens (`- - a` is two); a definition is read on the first one only.
        var lists: Int
        /// The line continues a table body (all containers matched, none opened).
        var inTableBody: Bool
        var lazy = false
    }

    private mutating func finishTextLine(_ number: Int, itemBullet: Int?, _ text: TextContext) {
        let line = lines[number]
        let s = line.content
        let parsed = itemBullet.flatMap { bullet -> TaskItem? in
            let task = TaskItem.parse(
                s, ending: line.ending, openComment: inComment ? openCommentColumn : nil, references: references)
            return task?.prefix.unicodeScalars.count == bullet ? task : nil
        }
        if var task = parsed {
            task.lineNumber = number
            if let parent = stack.dropLast().last(where: { $0.task != nil })?.task {
                task.parentIndex = parent
                tasks[parent].subtaskCount += 1
                if task.state == .done { tasks[parent].completedSubtaskCount += 1 }
            }
            stack[stack.count - 1].task = tasks.count
            tasks.append(task)
            lastLines.append(number)
        } else {
            attach(number)
        }
        let startsItem = itemBullet != nil
        if !previousParagraph, text.lists <= 1, startsDefinition(number, from: text.textAt, startsItem: startsItem) {
            inTable = false
            previousParagraph = false
            return
        }
        if !text.indented, isHeading(s, at: text.textAt) {
            if stack.isEmpty { headings.append(ScannedHeading(atx: s, at: text.textAt, line: number)) }
            inTable = false
            previousParagraph = false
            return
        }
        previousParagraph = true
        guard parsed == nil else {
            inTable = false
            return
        }
        // A `${toc}` line and a footnote are not paragraph text for a heading underline or a table.
        if itemBullet == nil, isTocLine(s, from: text.textAt) { return }
        if text.lists <= 1, isFootnoteDefinition(s, text.textAt) {
            inTable = false
            return
        }
        if text.inTableBody { return }
        inTable = false
        if !text.lazy, !inComment, let cells = tableCellCount(s, from: text.from), delimiterFollows(number, cells) {
            headerCells = cells
            return
        }
        plainText = true
        if paragraphStart == nil { paragraphStart = number }
    }

    /// Adds a non-blank line to the nearest enclosing task.
    mutating func attach(_ number: Int) {
        let s = lines[number].content
        guard s.contains(where: { !isSpace($0) }), let owner = stack.last(where: { $0.task != nil })?.task else {
            return
        }
        tasks[owner].attachedText.append(
            TaskAttachedLine(lineNumber: number, text: String(String.UnicodeScalarView(s))))
    }
}
