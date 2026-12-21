// swiftlint:disable identifier_name
// Index arithmetic over scalar arrays reads best with short names (`s`, `i`, `p`, `q`).

import Foundation

typealias Scalars = [Unicode.Scalar]

@inline(__always) func isSpace(_ c: Unicode.Scalar) -> Bool { c == " " || c == "\t" }

private func lower(_ c: Unicode.Scalar) -> Unicode.Scalar {
    c.value >= 65 && c.value <= 90 ? Unicode.Scalar(c.value + 32) ?? c : c
}

private func isASCIIDigit(_ c: Unicode.Scalar) -> Bool { c.value >= 48 && c.value <= 57 }

/// Tokens found in the text of a task. Of duplicated singular tokens (due, priority, recurrence, done)
/// the first one counts; the others stay plain text.
struct ScannedTokens {
    var due: (value: TaskDue, range: Range<Int>)?
    var priority: (value: TaskPriority, range: Range<Int>)?
    var recurrence: TaskRecurrence?
    var recurrenceRange: Range<Int>?
    var done: (value: TaskDate, range: Range<Int>)?
    var tags: [String] = []
    /// Ranges of the tags, in the order of `tags`.
    var tagRanges: [Range<Int>] = []
    var extraDue = false
    /// Ranges of every accepted token, in order.
    var ranges: [Range<Int>] = []
}

/// Scans `s[start..<end]` for tokens. Tokens are looked up anywhere, in any order, but never inside
/// inline code, links, URLs or inline `%% %%` comments.
func scanTokens(
    _ s: Scalars, from start: Int, to end: Int, openComment: Int? = nil, references: ReferenceLabels = []
) -> ScannedTokens {
    var mask = protectedMask(s, from: start, to: end, references)
    if let open = openComment, open < end {
        for index in max(open, start)..<end { mask[index] = true }
    }
    var scanner = TokenScanner(s: s, start: start, end: end, mask: mask)
    scanner.run()
    return scanner.result
}

private struct TokenScanner {
    let s: Scalars
    let start: Int
    let end: Int
    let mask: [Bool]
    var result = ScannedTokens()

    func isBoundary(_ k: Int) -> Bool {
        k >= end || isSpace(s[k]) || s[k] == "," || s[k] == ";" || s[k] == "." || s[k] == ")"
    }
    func free(_ r: Range<Int>) -> Bool { !r.contains { mask[$0] } }

    func parseTime(_ p: Int) -> (TaskTime, Int)? {
        var q = p
        while q < end, q - p < 2, isASCIIDigit(s[q]) { q += 1 }
        guard q > p, q < end, s[q] == ":", q + 3 <= end,
            let hour = digits(s, p, q - p), let minute = digits(s, q + 1, 2),
            let time = TaskTime(hour: hour, minute: minute)
        else { return nil }
        return (time, q + 3)
    }

    mutating func scanDue(_ i: Int) -> Int? {
        guard i + 11 <= end, let date = TaskDate.parse(s, at: i + 1) else { return nil }
        var stop = i + 11
        var time: TaskTime?
        // The time follows after exactly one space; `9:30` and `09:30` are both fine.
        if stop + 1 < end, s[stop] == " ", let parsed = parseTime(stop + 1), isBoundary(parsed.1) {
            time = parsed.0
            stop = parsed.1
        }
        guard isBoundary(stop), free(i..<stop) else { return nil }
        if result.due == nil {
            result.due = (TaskDue(date: date, time: time), i..<stop)
            result.ranges.append(i..<stop)
        } else {
            result.extraDue = true
        }
        return stop
    }

    mutating func scanDone(_ i: Int) -> Int? {
        let key: Scalars = Array("done:".unicodeScalars)
        guard i + 15 <= end, Array(s[i..<(i + 5)]) == key, let date = TaskDate.parse(s, at: i + 5) else { return nil }
        let stop = i + 15
        guard isBoundary(stop), free(i..<stop) else { return nil }
        if result.done == nil {
            result.done = (date, i..<stop)
            result.ranges.append(i..<stop)
        }
        return stop
    }

    mutating func scanPriority(_ i: Int) -> Int? {
        var stop = i
        while stop < end, s[stop] == "!" { stop += 1 }
        // A standalone word only: `Hurá!`, `!!!!` and `a!b` are not priorities.
        guard stop - i <= 3, stop >= end || isSpace(s[stop]), free(i..<stop), result.priority == nil,
            let value = TaskPriority(rawValue: stop - i)
        else { return nil }
        result.priority = (value, i..<stop)
        result.ranges.append(i..<stop)
        return stop
    }

    mutating func scanTag(_ i: Int) -> Int? {
        var stop = i + 1
        guard stop < end, s[stop].properties.isAlphabetic else { return nil }
        while stop < end {
            let c = s[stop]
            guard isTagScalar(c) else { break }
            stop += 1
        }
        let name = s[(i + 1)..<stop]
        guard isBoundary(stop), free(i..<stop), !isHexColor(name) else { return nil }
        // NFC, so the composed and the decomposed spelling (`é` / `e` + U+0301) are one tag.
        result.tags.append(String(String.UnicodeScalarView(name)).precomposedStringWithCanonicalMapping)
        result.tagRanges.append(i..<stop)
        result.ranges.append(i..<stop)
        return stop
    }

    /// End of `word` (ASCII, case-insensitive) at `p`, or nil.
    func matchWord(_ p: Int, _ word: String) -> Int? {
        let w = Array(word.unicodeScalars)
        guard p + w.count <= end else { return nil }
        for (offset, c) in w.enumerated() where lower(s[p + offset]) != c { return nil }
        return p + w.count
    }

    func parseUnit(_ p: Int) -> (TaskRecurrence.Unit, Int)? {
        for unit in TaskRecurrence.Unit.allCases {
            guard let e = matchWord(p, unit.rawValue) else { continue }
            if let plural = matchWord(e, "s"), isBoundary(plural) { return (unit, plural) }
            if isBoundary(e) { return (unit, e) }
        }
        return nil
    }

    func parseWeekday(_ p: Int) -> (TaskWeekday, Int)? {
        var q = p
        while q < end, s[q].value < 128, s[q].properties.isAlphabetic { q += 1 }
        guard q > p, let day = TaskWeekday(name: String(String.UnicodeScalarView(s[p..<q]))) else { return nil }
        return (day, q)
    }

    /// `mon,thu` at `p`: the days and the end of the list, or nil.
    func parseWeekdayList(_ p: Int) -> ([TaskWeekday], Int)? {
        var days: [TaskWeekday] = []
        var p = p
        var stop = p
        while let day = parseWeekday(p) {
            days.append(day.0)
            stop = day.1
            guard stop + 1 < end, s[stop] == ",", parseWeekday(stop + 1) != nil else { break }
            p = stop + 1
        }
        return days.isEmpty ? nil : (days, stop)
    }

    /// 1 to 4 ASCII digits at `p` with a value of at least 1, and their end.
    func parseCount(_ p: Int) -> (Int, Int)? {
        var q = p
        while q < end, isASCIIDigit(s[q]) { q += 1 }
        guard q > p, q - p <= 4, let count = digits(s, p, q - p), count >= 1 else { return nil }
        return (count, q)
    }

    /// The end of ` word` (a space, then `word` ending at a boundary) at `p`, or nil.
    func spacedWord(_ p: Int, _ word: String) -> Int? {
        guard p < end, s[p] == " ", let e = matchWord(p + 1, word), isBoundary(e) else { return nil }
        return e
    }

    /// ` on mon,thu` at `p`: the days and the end, or nil.
    func parseOnDays(_ p: Int) -> ([TaskWeekday], Int)? {
        guard let on = spacedWord(p, "on"), on < end, s[on] == " ", let list = parseWeekdayList(on + 1),
            isBoundary(list.1)
        else { return nil }
        return list
    }

    /// ` until YYYY-MM-DD` at `p`: the date and the end, or nil.
    func parseUntil(_ p: Int) -> (TaskDate, Int)? {
        guard let until = spacedWord(p, "until"), until + 11 <= end, s[until] == " ",
            let date = TaskDate.parse(s, at: until + 1), isBoundary(until + 11)
        else { return nil }
        return (date, until + 11)
    }

    /// ` <N>x` at `p`: the count and the end, or nil.
    func parseTimes(_ p: Int) -> (Int, Int)? {
        guard p < end, s[p] == " ", let (count, q) = parseCount(p + 1), q < end, lower(s[q]) == "x", isBoundary(q + 1)
        else { return nil }
        return (count, q + 1)
    }

    mutating func scanRecurrence(_ i: Int) -> Int? {
        guard let afterKeyword = matchWord(i, "every"), afterKeyword < end, s[afterKeyword] == " " else { return nil }
        let p = afterKeyword + 1
        var rule: TaskRecurrence.Rule?
        var stop = p
        if p < end, isASCIIDigit(s[p]) {
            guard let (count, q) = parseCount(p), q < end, s[q] == " ", let unit = parseUnit(q + 1) else { return nil }
            rule = .interval(count: count, unit: unit.0)
            stop = unit.1
        } else if let e = matchWord(p, "weekday"), isBoundary(e) {
            rule = .workdays
            stop = e
        } else if let unit = parseUnit(p) {
            rule = .interval(count: 1, unit: unit.0)
            stop = unit.1
        } else if let (days, e) = parseWeekdayList(p) {
            rule = .weekdays(days, weeks: 1)
            stop = e
        }
        guard var value = rule.map({ TaskRecurrence($0) }), isBoundary(stop), free(i..<stop),
            result.recurrence == nil
        else { return nil }
        // Optional parts in this order; one that does not fit stays plain text, the rule before it still counts.
        if case .interval(let weeks, .week) = value.rule, let (days, e) = parseOnDays(stop), free(stop..<e) {
            value.rule = .weekdays(days, weeks: weeks)
            stop = e
        }
        if let after = spacedWord(stop, "after"), let done = spacedWord(after, "done"), free(stop..<done) {
            value.afterDone = true
            stop = done
        }
        if let (date, e) = parseUntil(stop), free(stop..<e) {
            value.end = .until(date)
            stop = e
        } else if let (count, e) = parseTimes(stop), free(stop..<e) {
            value.end = .count(count)
            stop = e
        }
        result.recurrence = value
        result.recurrenceRange = i..<stop
        result.ranges.append(i..<stop)
        return stop
    }

    mutating func run() {
        var i = start
        while i < end {
            guard !isSpace(s[i]) else { i += 1; continue }
            var tokenEnd: Int?
            if i == start || isSpace(s[i - 1]), !mask[i] {
                switch s[i] {
                case "@": tokenEnd = scanDue(i)
                case "d": tokenEnd = scanDone(i)
                case "!": tokenEnd = scanPriority(i)
                case "#": tokenEnd = scanTag(i)
                case "e", "E": tokenEnd = scanRecurrence(i)
                default: break
                }
            }
            if let end = tokenEnd {
                i = end
            } else {
                while i < self.end, !isSpace(s[i]) { i += 1 }
            }
        }
    }
}

/// Letters, decimal digits, combining marks (decomposed accents) and `- _ /` may continue a tag.
func isTagScalar(_ c: Unicode.Scalar) -> Bool {
    switch c.properties.generalCategory {
    case .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber: return true
    default: return c.properties.isAlphabetic || c == "-" || c == "_" || c == "/"
    }
}

/// `#` + 3, 4, 6 or 8 hex characters with at least one digit is a color, not a tag (docs/02); `#face` is a tag.
private func isHexColor(_ name: ArraySlice<Unicode.Scalar>) -> Bool {
    guard [3, 4, 6, 8].contains(name.count) else { return false }
    var hasDigit = false
    for scalar in name {
        switch scalar.value {
        case 48...57: hasDigit = true
        case 65...70, 97...102: break
        default: return false
        }
    }
    return hasDigit
}

/// Marks scalars where tokens must not be recognized: inline code (any backtick count), `[[wikilinks]]`,
/// `[text](url)` and defined reference links, `<autolinks>`, `<!-- html comments -->`, `$math$`, bare URLs and inline `%% comments %%`.
private func protectedMask(_ s: Scalars, from lo: Int, to hi: Int, _ references: ReferenceLabels) -> [Bool] {
    var mask = [Bool](repeating: false, count: s.count)
    func mark(_ a: Int, _ b: Int) { for x in a..<min(b, hi) { mask[x] = true } }
    func find(_ first: Unicode.Scalar, from p: Int) -> Int? {
        var q = p
        while q + 1 < hi {
            if s[q] == first, s[q + 1] == first { return q }
            q += 1
        }
        return nil
    }

    var i = lo
    while i < hi {
        let c = s[i]
        if c == "\\" {
            i += 2
        } else if c == "`" {
            if let e = codeSpanEnd(s, i, hi) { mark(i, e); i = e } else { i += backtickRun(s, i, hi) }
        } else if c == "[", i + 1 < hi, s[i + 1] == "[", let e = find("]", from: i + 2) {
            mark(i, e + 2)
            i = e + 2
        } else if c == "[", let e = linkEnd(s, i, hi) {
            mark(i, e)
            i = e
        } else if c == "[", let e = referenceLinkEnd(s, i, lo, hi, references) {
            mark(i, e)
            i = e
        } else if c == "<", let e = htmlCommentEnd(s, i, hi) ?? autolinkEnd(s, i, hi) {
            mark(i, e)
            i = e
        } else if c == "$", let e = mathEnd(s, i, hi) {
            mark(i, e)
            i = e
        } else if c == "%", i + 1 < hi, s[i + 1] == "%", let e = find("%", from: i + 2) {
            mark(i, e + 2)
            i = e + 2
        } else {
            i += 1
        }
    }
    // Bare URLs: a whitespace-delimited word with a scheme or `www.`.
    var w = lo
    while w < hi {
        while w < hi, isSpace(s[w]) { w += 1 }
        var e = w
        while e < hi, !isSpace(s[e]) { e += 1 }
        if e > w {
            let text = String(String.UnicodeScalarView(s[w..<e]))
            if text.contains("://") || text.lowercased().hasPrefix("www.") { mark(w, e) }
        }
        w = e
    }
    return mask
}

func backtickRun(_ s: Scalars, _ i: Int, _ hi: Int) -> Int {
    var n = 0
    while i + n < hi, s[i + n] == "`" { n += 1 }
    return n
}

/// End (exclusive) of the code span opened by the backtick run at `i`, or nil when it is not closed.
func codeSpanEnd(_ s: Scalars, _ i: Int, _ hi: Int) -> Int? {
    let n = backtickRun(s, i, hi)
    var j = i + n
    while j < hi {
        guard s[j] == "`" else { j += 1; continue }
        let r = backtickRun(s, j, hi)
        if r == n { return j + r }
        j += r
    }
    return nil
}

/// The `]` that closes the `[` at `open`: nested brackets, escaped brackets and code spans are skipped.
/// End (exclusive) of the reference link or image that starts with the `[` at `open`, or nil.
private func referenceLinkEnd(_ s: Scalars, _ open: Int, _ lo: Int, _ hi: Int, _ labels: ReferenceLabels) -> Int? {
    guard !labels.isEmpty, let close = bracketEnd(s, open, hi) else { return nil }
    return referenceEnd(s, text: open...close, bang: open > lo && s[open - 1] == "!", hi, labels)
}

func bracketEnd(_ s: Scalars, _ open: Int, _ hi: Int) -> Int? {
    var depth = 1
    var close = open + 1
    while close < hi {
        if s[close] == "\\" {
            close += 2
            continue
        }
        if s[close] == "`", let end = codeSpanEnd(s, close, hi) {
            close = end
            continue
        }
        if s[close] == "[" {
            depth += 1
        } else if s[close] == "]" {
            depth -= 1
            if depth == 0 { return close }
        }
        close += 1
    }
    return nil
}

/// End (exclusive) of `[text](url)` starting at `open`, or nil. The label may contain nested brackets,
/// escaped brackets and code spans.
func linkEnd(_ s: Scalars, _ open: Int, _ hi: Int) -> Int? {
    guard let close = bracketEnd(s, open, hi), close + 1 < hi, s[close + 1] == "(" else { return nil }
    var parens = 0
    var j = close + 1
    while j < hi {
        if s[j] == "\\" {
            j += 2
            continue
        }
        if s[j] == "(" {
            parens += 1
        } else if s[j] == ")" {
            parens -= 1
            if parens == 0 { return j + 1 }
        }
        j += 1
    }
    return nil
}

/// End (exclusive) of an inline `<!-- ... -->` starting at `open`, or nil.
private func htmlCommentEnd(_ s: Scalars, _ open: Int, _ hi: Int) -> Int? {
    let head: Scalars = ["<", "!", "-", "-"]
    guard open + 4 <= hi, Array(s[open..<(open + 4)]) == head else { return nil }
    var j = open + 4
    while j + 2 < hi {
        if s[j] == "-", s[j + 1] == "-", s[j + 2] == ">" { return j + 3 }
        j += 1
    }
    return nil
}

/// End (exclusive) of inline math `$...$` starting at `open`, or nil. The opening `$` is followed and the
/// closing one preceded by a non-space, and the closing one is not followed by a digit (so `$5 and $6` is text).
private func mathEnd(_ s: Scalars, _ open: Int, _ hi: Int) -> Int? {
    guard open + 1 < hi, !isSpace(s[open + 1]), s[open + 1] != "$" else { return nil }
    var j = open + 2
    while j < hi {
        if s[j] == "\\" {
            j += 2
            continue
        }
        if s[j] == "$", !isSpace(s[j - 1]), j + 1 >= hi || !(s[j + 1].value >= 48 && s[j + 1].value <= 57) {
            return j + 1
        }
        j += 1
    }
    return nil
}

/// End (exclusive) of `<scheme:...>` starting at `open`, or nil.
private func autolinkEnd(_ s: Scalars, _ open: Int, _ hi: Int) -> Int? {
    var j = open + 1
    while j < hi, s[j].value < 128, s[j].properties.isAlphabetic { j += 1 }
    guard j > open + 1, j < hi, s[j] == ":" else { return nil }
    while j < hi, !isSpace(s[j]), s[j] != ">" { j += 1 }
    return j < hi && s[j] == ">" ? j + 1 : nil
}

/// Positions of `%%` outside inline code in `s`. The text in `skipped` is not scanned at all: the marker of a callout,
/// `[!name]{.red}`, is no text (a `%%` or a backtick in its braces is nothing, the preview drops them).
func commentMarkers(_ s: Scalars, skipping skipped: Range<Int>? = nil) -> [Int] {
    var result: [Int] = []
    var i = 0
    while i < s.count {
        if let skipped, i == skipped.lowerBound {
            i = skipped.upperBound
        } else if s[i] == "`" {
            i = codeSpanEnd(s, i, s.count) ?? i + backtickRun(s, i, s.count)
        } else if s[i] == "%", i + 1 < s.count, s[i + 1] == "%" {
            result.append(i)
            i += 2
        } else {
            i += 1
        }
    }
    return result
}

/// End of the marker `[!name]{…}` and its fold sign that starts at `start`, when the line is the first line of a
/// callout (the caller knows that a quote opens just before): a name that is not empty after trimming (white space as
/// `String.prototype.trim` knows it), optional braces without braces inside, an optional `+` or `-`, then a space or
/// the line end. The same rule as `LineScanner.calloutEnd` in `MarkdownKit` (this package does not depend on it).
func calloutMarkerEnd(_ s: Scalars, from start: Int) -> Int? {
    guard start + 3 < s.count, s[start] == "[", s[start + 1] == "!" else { return nil }
    var i = start + 2
    var hasName = false
    while i < s.count, s[i] != "]" {
        if !(s[i].properties.isWhitespace && s[i] != "\u{85}") && s[i] != "\u{FEFF}" { hasName = true }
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

// swiftlint:enable identifier_name
