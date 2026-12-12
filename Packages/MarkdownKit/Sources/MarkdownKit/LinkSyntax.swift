// Index arithmetic over scalar arrays reads best with short names.

import Foundation

/// The parts of `(destination "title")`, see `linkDestination`.
struct LinkDestination {
    var target: Range<Int>
    var title: Range<Int>?
    /// End (exclusive) after the `)`.
    var end: Int
}

/// The `(destination "title")` that starts at `open` (the `(`): the range of the destination without `<>`, the
/// range of the title without its quotes (nil without a title) and the end (exclusive) after the `)`. Parentheses
/// inside `<...>` and in quoted titles do not count, escaped ones and balanced ones in a plain destination do.
func linkDestination(_ s: Scalars, _ open: Int, _ hi: Int) -> LinkDestination? {
    var j = open + 1
    while j < hi, isSpace(s[j]) { j += 1 }
    guard let target = j < hi && s[j] == "<" ? angleDestination(s, j, hi) : plainDestination(s, j, hi) else {
        return nil
    }
    j = target.end
    let afterTarget = j
    while j < hi, isSpace(s[j]) { j += 1 }
    var title: Range<Int>?
    if j > afterTarget, j < hi, s[j] == "\"" || s[j] == "'" || s[j] == "(" {
        guard let titleEnd = titleEnd(s, j, hi) else { return nil }
        title = (j + 1)..<(titleEnd - 1)
        j = titleEnd
        while j < hi, isSpace(s[j]) { j += 1 }
    }
    guard j < hi, s[j] == ")" else { return nil }
    return LinkDestination(target: target.range, title: title, end: j + 1)
}

/// `<destination>` starting at `open`: the range inside the brackets and the index after `>`.
func angleDestination(_ s: Scalars, _ open: Int, _ hi: Int) -> (range: Range<Int>, end: Int)? {
    var j = open + 1
    while j < hi, s[j] != ">" {
        if s[j] == "<" { return nil }
        j += s[j] == "\\" ? 2 : 1
    }
    guard j < hi else { return nil }
    return (open + 1..<j, j + 1)
}

/// A destination without brackets: no spaces, parentheses balanced or escaped.
func plainDestination(_ s: Scalars, _ start: Int, _ hi: Int) -> (range: Range<Int>, end: Int)? {
    var j = start
    var depth = 0
    // No space and no control character (a no-break space is part of the destination).
    while j < hi, s[j].value > 32, s[j].value != 127 {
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
    guard depth == 0 else { return nil }
    let end = min(j, hi)
    return (start..<end, end)
}

/// End (exclusive) of the title `"..."`, `'...'` or `(...)` starting at `open`.
func titleEnd(_ s: Scalars, _ open: Int, _ hi: Int) -> Int? {
    let close: Unicode.Scalar = s[open] == "(" ? ")" : s[open]
    var j = open + 1
    while j < hi, s[j] != close { j += s[j] == "\\" ? 2 : 1 }
    return j < hi ? j + 1 : nil
}

/// End (exclusive) of an inline `<!-- ... -->` starting at `open`, or nil.
func htmlCommentEnd(_ s: Scalars, _ open: Int, _ hi: Int) -> Int? {
    let head: Scalars = ["<", "!", "-", "-"]
    guard open + 4 <= hi, Array(s[open..<(open + 4)]) == head else { return nil }
    var j = open + 4
    while j + 2 < hi {
        if s[j] == "-", s[j + 1] == "-", s[j + 2] == ">" { return j + 3 }
        j += 1
    }
    return nil
}
