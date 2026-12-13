import Foundation

// The block helpers of the scanner that `MarkdownKit` has too (tables, setext underlines, `${toc}`): the two have
// to agree on what a line is, or a task that the editor shows would be missing in the list.

/// The number of lines that the frontmatter of the note takes (0 without one), as in `MarkdownKit`: it starts with a
/// `---` on the first line (after a BOM) and ends with the next `---` or `...`. One that is never closed is plain
/// text. A task in it (a YAML block scalar) is no task: the lines stay in place, only the scan starts after them.
func frontmatterLength(of lines: [SourceLine]) -> Int {
    guard let first = lines.first?.content else { return 0 }
    let bom = first.first == "\u{FEFF}" ? 1 : 0
    guard isFrontmatterBoundary(first, from: bom, closing: false) else { return 0 }
    for number in lines.indices.dropFirst() where isFrontmatterBoundary(lines[number].content, from: 0, closing: true) {
        return number + 1
    }
    return 0
}

/// `---` (opening), or `---` / `...` (closing), with only spaces after it.
private func isFrontmatterBoundary(_ s: Scalars, from: Int, closing: Bool) -> Bool {
    guard s.count >= from + 3 else { return false }
    let head = s[from]
    guard head == "-" || (closing && head == ".") else { return false }
    return s[from + 1] == head && s[from + 2] == head && s[(from + 3)...].allSatisfy(isSpace)
}

/// An ATX heading (`#` to `######` and a space or the line end) at `i`.
func isHeading(_ s: Scalars, at i: Int) -> Bool {
    guard s[i] == "#" else { return false }
    var end = i
    while end < s.count, s[end] == "#" { end += 1 }
    return end - i <= 6 && (end == s.count || isSpace(s[end]))
}

/// `---`, `***` or `___` (three or more, spaces allowed between) and nothing else on the line.
func isThematicBreak(_ s: Scalars, from: Int) -> Bool {
    guard from < s.count, s[from] == "-" || s[from] == "*" || s[from] == "_" else { return false }
    var count = 0
    for scalar in s[from...] {
        if scalar == s[from] {
            count += 1
        } else if !isSpace(scalar) {
            return false
        }
    }
    return count >= 3
}

/// A setext underline: `=` or `-` characters only, then spaces.
func isSetextUnderline(_ s: Scalars, at i: Int) -> Bool {
    guard i < s.count, s[i] == "=" || s[i] == "-" else { return false }
    var end = i
    while end < s.count, s[end] == s[i] { end += 1 }
    return s[end...].allSatisfy(isSpace)
}

/// `${toc}` and nothing else on the line.
func isTocLine(_ s: Scalars, from i: Int) -> Bool {
    guard i + 6 <= s.count, s[i] == "$", s[i + 1] == "{", s[i + 2] == "t", s[i + 3] == "o", s[i + 4] == "c",
        s[i + 5] == "}"
    else { return false }
    return s[(i + 6)...].allSatisfy(isSpace)
}

/// Positions of unescaped `|` in `s[from...]`.
private func unescapedPipes(_ s: Scalars, from: Int) -> [Int] {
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
private func tableCells(_ s: Scalars, from: Int) -> [Range<Int>]? {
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
func tableCellCount(_ s: Scalars, from: Int) -> Int? { tableCells(s, from: from)?.count }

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
