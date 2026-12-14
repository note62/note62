import Foundation

// The rest of the tokens of a line: texts, directives, labels, arrows, numbers and words.
extension DiagramLineRun {
    // MARK: Strings and directives

    mutating func scanString() -> Bool {
        guard units[i] == 0x22 else { return false }
        var j = i + 1
        while j < hi, units[j] != 0x22 {
            if units[j] == 0x5C, j + 1 < hi { j += 1 }
            j += 1
        }
        let close = j < hi ? j + 1 : hi
        add(.string, i, close)
        i = close
        return true
    }

    /// `@startuml`, `!include`, `!theme` of PlantUML, at the start of a line.
    mutating func scanDirective() -> Bool {
        guard language == .plantuml, atLineStart, units[i] == 0x40 || units[i] == 0x21 else { return false }
        var j = i + 1
        while isIdent(at(j)) { j += 1 }
        guard j > i + 1 else { return false }
        add(.keyword, i, j)
        i = j
        return true
    }

    // MARK: Labels of nodes and messages

    /// The label of a node: `A[Text]`, `B(Text)`, `C{Text}` (Mermaid), `[Component]`, `(use case)` (PlantUML).
    mutating func scanLabel() -> Bool {
        let ch = units[i]
        guard ch == 0x5B || ch == 0x28 || ch == 0x7B, startsLabel(ch), let close = groupEnd() else { return false }
        add(.string, i, close)
        i = close
        return true
    }

    private func startsLabel(_ ch: UInt16) -> Bool {
        switch language {
        case .mermaid:
            return isIdent(at(i - 1))
        case .plantuml:
            guard ch != 0x7B, let next = at(i + 1), next != 0x20 else { return false }
            return i == lo || at(i - 1) == 0x20 || at(i - 1) == 0x09
        case .graphviz:
            return false
        }
    }

    /// The end of the group of brackets that opens at `i`, nil when it is not closed on the line. The scans of one
    /// line share a budget (see `labelBudget`): a line of many openers that never close is not read again from
    /// each of them, the labels after the budget is spent stay unstyled.
    private mutating func groupEnd() -> Int? {
        var depth = 0
        var j = i
        defer { labelSteps += j - i }
        while j < hi {
            guard labelSteps + (j - i) < labelBudget else { return nil }
            let ch = units[j]
            if ch == 0x22 {
                guard let close = index(of: 0x22, from: j + 1) else {
                    j = hi
                    return nil
                }
                j = close
            } else if ch == 0x5B || ch == 0x28 || ch == 0x7B {
                depth += 1
            } else if ch == 0x5D || ch == 0x29 || ch == 0x7D {
                depth -= 1
                if depth == 0 { return j + 1 }
            }
            j += 1
        }
        return nil
    }

    /// `:` after an arrow (or after `note`, `title`): the rest of the line is the text of the message.
    mutating func scanColon() -> Bool {
        guard language != .graphviz, units[i] == 0x3A else { return false }
        if at(i + 1) == 0x3A {
            while at(i) == 0x3A { i += 1 }
            return true
        }
        guard seenOperator || rules.colonText.contains(firstWord) else {
            i += 1
            return true
        }
        var start = i + 1
        while at(start) == 0x20 || at(start) == 0x09 { start += 1 }
        var stop = hi
        while stop > start, units[stop - 1] == 0x20 || units[stop - 1] == 0x09 { stop -= 1 }
        add(.string, start, stop)
        i = hi
        return true
    }

    // MARK: Arrows

    mutating func scanArrow() -> Bool {
        guard let close = arrowEnd() else { return false }
        add(.operator, i, close)
        i = close
        seenOperator = true
        if language == .mermaid, at(i) == 0x7C {
            // `-->|text|`: the label of an edge.
            let stop = index(of: 0x7C, from: i + 1).map { $0 + 1 } ?? hi
            add(.string, i, stop)
            i = stop
        }
        return true
    }

    private func isLineChar(_ ch: UInt16?) -> Bool { ch == 0x2D || ch == 0x3D || ch == 0x2E }

    private func isArrowMarker(_ ch: UInt16) -> Bool { ch == 0x78 || ch == 0x6F || ch == 0x2A || ch == 0x29 }

    private func isCore(_ ch: UInt16?) -> Bool { isLineChar(ch) || ch == 0x3C || ch == 0x3E || ch == 0x7E }

    /// Where the arrow that starts at `i` ends: a run of `- = . < > ~` (with a `|` or `*` inside, a `[#red]` for
    /// PlantUML) of at least two characters with a line in it, and a marker `x`, `o`, `*` after it.
    private mutating func arrowEnd() -> Int? {
        guard i >= arrowlessUntil else { return nil }
        let ch = units[i]
        var j = i
        if ch == 0x2A || (ch == 0x6F && language != .graphviz && !isIdent(at(i - 1))) {
            guard isLineChar(at(i + 1)) else { return nil }
            j += 1
        } else if !isCore(ch) {
            return nil
        }
        var hasLine = false
        while j < hi {
            let ch = units[j]
            if isCore(ch) {
                hasLine = hasLine || isLineChar(ch)
                j += 1
            } else if (ch == 0x7C || ch == 0x2A) && j > i && isCore(at(j + 1)) {
                j += 1
            } else if ch == 0x5B, language == .plantuml, hasLine, j < noBracketFrom {
                guard let close = index(of: 0x5D, from: j) else {
                    noBracketFrom = j
                    break
                }
                j = close + 1
            } else {
                break
            }
        }
        guard hasLine else {
            // Every later start inside this run reads up to the same `j` and finds no line either.
            arrowlessUntil = j
            return nil
        }
        guard j - i >= 2 else { return nil }
        if let marker = at(j), isArrowMarker(marker), !isIdent(at(j + 1)) { j += 1 }
        return j
    }

    // MARK: Numbers and words

    mutating func scanNumber() -> Bool {
        guard isDigit(at(i)) else { return false }
        var j = i
        while isDigit(at(j)) { j += 1 }
        if at(j) == 0x2E, isDigit(at(j + 1)) {
            j += 1
            while isDigit(at(j)) { j += 1 }
        }
        // A unit (`30d`, `2px`, `50%`).
        while let ch = at(j), isIdent(ch) && !isDigit(ch) || ch == 0x25 { j += 1 }
        add(.number, i, j)
        i = j
        return true
    }

    mutating func scanWord() -> Bool {
        guard isIdent(at(i)), !isDigit(at(i)) else { return false }
        var j = i
        while isIdent(at(j)) { j += 1 }
        var word = text(i, j)
        // `stateDiagram-v2`, `sankey-beta`, `cherry-pick`.
        if atLineStart, at(j) == 0x2D, isIdent(at(j + 1)) {
            var k = j + 1
            while isIdent(at(k)) { k += 1 }
            let longer = text(i, k)
            if rules.lineStart.contains(longer) {
                word = longer
                j = k
            }
        }
        let keyword = isKeyword(word)
        if atLineStart { firstWord = word }
        if keyword { add(.keyword, i, j) }
        wordCount += 1
        i = j
        return true
    }

    private func isKeyword(_ word: String) -> Bool {
        if atLineStart && rules.lineStart.contains(word) { return true }
        if rules.anywhere.contains(word) { return true }
        return language == .mermaid && wordCount == 1 && DiagramRules.mermaidDirectionHeads.contains(firstWord)
            && DiagramRules.mermaidDirections.contains(word)
    }
}
