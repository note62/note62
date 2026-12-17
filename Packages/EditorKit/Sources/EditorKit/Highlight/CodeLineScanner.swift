import Foundation

/// Scans one line of a code block into tokens (docs/03), with the kinds of the diagram sources. Light on
/// purpose: no parser, and the only state that goes from line to line is an open comment or string, so an edit
/// changes its line and, while the state differs, the lines after it. What it does not know stays unstyled.
struct CodeLineScanner: Sendable {
    let language: CodeLanguage
    private let rules: CodeRules

    init(language: CodeLanguage) {
        self.language = language
        rules = CodeRules.rules(for: language)
    }

    /// The tokens of `units[lo..<end]`, a line with its terminator (if it has one), at `base` + their index,
    /// and the state the next line starts in.
    func scan(
        _ units: [UInt16], from lo: Int, to end: Int, state: CodeScanState, base: Int = 0
    ) -> (tokens: [DiagramToken], state: CodeScanState) {
        var run = CodeLineRun(units: units, lo: lo, end: end, language: language, rules: rules, base: base)
        run.scanLine(state: state)
        return (run.tokens, run.state)
    }
}

/// The state of the scan of one line.
struct CodeLineRun {
    let units: [UInt16]
    let lo: Int
    /// The end of the text of the line, before the terminator.
    let hi: Int
    let language: CodeLanguage
    let rules: CodeRules
    let base: Int
    var i: Int
    var tokens: [DiagramToken] = []
    var state = CodeScanState.none
    /// Nothing but spaces (and, in YAML, `- ` marks) so far: a key may start here.
    var atKeyStart = true
    /// The mark just scanned (`- `) leaves a key possible after it.
    var keepKeyStart = false
    /// HTML: inside a tag, from its name up to the `>`.
    var inTag = false
    /// HTML: the line starts right after an `=`, so a quote at its start opens the value.
    var pendingValue = false
    /// Where a shell `${` found no `}` up to the end of the line.
    var noBraceFrom = Int.max

    init(units: [UInt16], lo: Int, end: Int, language: CodeLanguage, rules: CodeRules, base: Int) {
        self.units = units
        self.lo = lo
        self.language = language
        self.rules = rules
        self.base = base
        var hi = end
        if hi > lo, units[hi - 1] == 0x0A { hi -= 1 }
        if hi > lo, units[hi - 1] == 0x0D { hi -= 1 }
        self.hi = hi
        i = lo
    }

    mutating func scanLine(state start: CodeScanState) {
        switch start {
        case .none: break
        case .blockComment: closeBlockComment(opening: lo, from: lo)
        case .markupComment: closeMarkupComment(opening: lo, from: lo)
        case .markupTag: inTag = true
        case .markupTagValue:
            inTag = true
            pendingValue = true
        case .string(let quote, let triple):
            scanString(opening: lo, quote: quote, triple: triple, from: lo)
            // An attribute value that went over lines: the tag goes on after it.
            inTag = language == .html
        }
        while i < hi { step() }
        if inTag, state == .none { state = tagState(continuing: start) }
    }

    /// The state of a line that ends inside a tag: waiting for a value when its last unit is `=` (or the line is
    /// blank and the state was waiting already).
    private func tagState(continuing start: CodeScanState) -> CodeScanState {
        var j = hi
        while j > lo, units[j - 1] == 0x20 || units[j - 1] == 0x09 { j -= 1 }
        if j == lo { return start == .markupTagValue ? .markupTagValue : .markupTag }
        return units[j - 1] == 0x3D ? .markupTagValue : .markupTag
    }

    private mutating func step() {
        let ch = units[i]
        if ch == 0x20 || ch == 0x09 {
            i += 1
            return
        }
        keepKeyStart = false
        if language == .html {
            if !(scanMarkup() || scanQuoted()) { i += 1 }
            atKeyStart = false
            return
        }
        let handled =
            scanComment() || scanShellEscape() || scanYAMLKey() || scanQuoted() || scanVariable() || scanAttribute()
            || scanNumber()
            || scanWord()
            || scanOperator()
        if !handled { i += 1 }
        if !keepKeyStart { atKeyStart = false }
    }

    // MARK: Helpers

    mutating func add(_ kind: DiagramTokenKind, _ from: Int, _ to: Int) {
        guard from < to else { return }
        tokens.append(DiagramToken(kind: kind, range: (from + base)..<(to + base)))
    }

    func at(_ index: Int) -> UInt16? { index >= lo && index < hi ? units[index] : nil }

    static func isIdentStart(_ ch: UInt16?) -> Bool {
        guard let ch else { return false }
        return (ch >= 0x41 && ch <= 0x5A) || (ch >= 0x61 && ch <= 0x7A) || ch == 0x5F || ch > 0x7F
    }

    static func isHexDigit(_ ch: UInt16?, hex: Bool) -> Bool {
        guard let ch else { return false }
        return isDigit(ch) || (hex && ((ch >= 0x41 && ch <= 0x46) || (ch >= 0x61 && ch <= 0x66)))
    }

    static func isDigit(_ ch: UInt16?) -> Bool { ch.map { $0 >= 0x30 && $0 <= 0x39 } ?? false }

    func isIdent(_ ch: UInt16?) -> Bool {
        Self.isIdentStart(ch) || Self.isDigit(ch) || (language == .javascript && ch == 0x24)
            || (rules.hyphenIdent && ch == 0x2D)
    }

    func isSpace(_ ch: UInt16?) -> Bool { ch == nil || ch == 0x20 || ch == 0x09 }

    // MARK: Comments

    private mutating func scanComment() -> Bool {
        let ch = units[i]
        if rules.hashComment, ch == 0x23 {
            // In a shell and YAML a `#` inside a word is not a comment.
            guard language == .python || i == lo || isSpace(at(i - 1)) || startsWord(after: at(i - 1)) else {
                return false
            }
            add(.comment, i, hi)
            i = hi
            return true
        }
        if rules.dashComment, ch == 0x2D, at(i + 1) == 0x2D {
            add(.comment, i, hi)
            i = hi
            return true
        }
        guard ch == 0x2F, rules.slashComment || rules.blockComment else { return false }
        if rules.slashComment, at(i + 1) == 0x2F {
            add(.comment, i, hi)
            i = hi
            return true
        }
        if rules.blockComment, at(i + 1) == 0x2A {
            closeBlockComment(opening: i, from: i + 2)
            return true
        }
        return false
    }

    /// `;`, `&`, `|`, `(`, `)`, `<` and `>` end a word of a shell, so a `#` after them starts a comment.
    private func startsWord(after unit: UInt16?) -> Bool {
        guard language == .shell, let unit else { return false }
        return [0x3B, 0x26, 0x7C, 0x28, 0x29, 0x3C, 0x3E].contains(unit)
    }

    /// A block comment opened at `opening`, searched for its end from `start`.
    private mutating func closeBlockComment(opening: Int, from start: Int) {
        var j = start
        while j + 1 < hi {
            if units[j] == 0x2A, units[j + 1] == 0x2F {
                add(.comment, opening, j + 2)
                i = j + 2
                return
            }
            j += 1
        }
        add(.comment, opening, hi)
        state = .blockComment
        i = hi
    }

    /// A `<!-- … -->` comment of HTML opened at `opening`, searched for its end from `start`.
    private mutating func closeMarkupComment(opening: Int, from start: Int) {
        var j = start
        while j + 2 < hi {
            if units[j] == 0x2D, units[j + 1] == 0x2D, units[j + 2] == 0x3E {
                add(.comment, opening, j + 3)
                i = j + 3
                return
            }
            j += 1
        }
        add(.comment, opening, hi)
        state = .markupComment
        i = hi
    }

    // MARK: Strings

    private mutating func scanQuoted() -> Bool {
        let ch = units[i]
        guard rules.quotes.contains(ch) else { return false }
        guard opensString(at: i) else { return false }
        // A JSON string followed by `:` is a key.
        let triple = rules.tripleQuotes && at(i + 1) == ch && at(i + 2) == ch
        scanString(opening: i, quote: ch, triple: triple, from: i + (triple ? 3 : 1))
        if language == .json, state == .none, isKey(afterIndex: i) { recolorLast(.keyword) }
        return true
    }

    /// A quote in the middle of a plain YAML scalar (`it's`) does not open a string.
    private func opensString(at index: Int) -> Bool {
        if language == .rust, units[index] == 0x27 {
            // A lifetime (`'a`) is not a character literal (`'a'`, `'\n'`).
            return at(index + 1) == 0x5C || at(index + 2) == 0x27
        }
        guard language == .yaml || language == .html else { return true }
        if language == .html, !inTag { return false }
        var j = index - 1
        while j >= lo, units[j] == 0x20 || units[j] == 0x09 { j -= 1 }
        guard j >= lo else { return language == .yaml || pendingValue }
        // In HTML only the value of an attribute is a string, not an apostrophe in the text.
        if language == .html { return units[j] == 0x3D }
        return [0x3A, 0x2D, 0x2C, 0x5B, 0x7B, 0x3F].contains(units[j])
    }

    /// Whether the next unit after spaces, from `index`, is a `:`.
    private func isKey(afterIndex index: Int) -> Bool {
        var j = index
        while j < hi, units[j] == 0x20 || units[j] == 0x09 { j += 1 }
        return j < hi && units[j] == 0x3A
    }

    private mutating func recolorLast(_ kind: DiagramTokenKind) {
        guard let last = tokens.last else { return }
        tokens[tokens.count - 1] = DiagramToken(kind: kind, range: last.range)
    }

    /// The string that opened at `opening` (or on an earlier line), searched for its end from `start`.
    private mutating func scanString(opening: Int, quote: UInt16, triple: Bool, from start: Int) {
        var j = start
        var piece = opening
        // Kotlin raw strings (`"""`) take no escapes.
        let escapes = !rules.noEscapeQuotes.contains(quote) && !(triple && language == .kotlin)
        let splitsVariables = language == .shell && quote == 0x22
        while j < hi {
            let ch = units[j]
            if escapes, ch == 0x5C {
                if j + 1 >= hi {
                    // A backslash at the end of the line: the string goes on.
                    add(.string, piece, hi)
                    state = .string(quote: quote, triple: triple)
                    i = hi
                    return
                }
                j += 2
                continue
            }
            if ch == quote {
                if !triple {
                    add(.string, piece, j + 1)
                    i = j + 1
                    return
                }
                if at(j + 1) == quote, at(j + 2) == quote {
                    add(.string, piece, j + 3)
                    i = j + 3
                    return
                }
            }
            if splitsVariables, ch == 0x24, let close = variableEnd(at: j) {
                add(.string, piece, j)
                add(.operator, j, close)
                piece = close
                j = close
                continue
            }
            j += 1
        }
        add(.string, piece, hi)
        i = hi
        if triple || rules.multilineQuotes.contains(quote) { state = .string(quote: quote, triple: triple) }
    }

    // MARK: Shell variables

    /// The end of the variable that starts with the `$` at `index`: `$X`, `${X}`, `$1`, `$?`.
    private mutating func variableEnd(at index: Int) -> Int? {
        guard let next = at(index + 1) else { return nil }
        if next == 0x7B {
            // A `${` without `}` up to the end of the line: no later one finds a `}` either.
            guard index < noBraceFrom else { return nil }
            var j = index + 2
            while j < hi {
                if units[j] == 0x7D { return j + 1 }
                j += 1
            }
            noBraceFrom = index
            return nil
        }
        if Self.isIdentStart(next) {
            var j = index + 2
            while isIdent(at(j)) { j += 1 }
            return j
        }
        if Self.isDigit(next) { return index + 2 }
        if [0x3F, 0x40, 0x23, 0x24, 0x21, 0x2A, 0x2D].contains(next) { return index + 2 }
        return nil
    }

    /// A backslash outside strings escapes the next unit (`\"`), so it opens nothing.
    private mutating func scanShellEscape() -> Bool {
        guard language == .shell, units[i] == 0x5C else { return false }
        i = min(i + 2, hi)
        return true
    }

    private mutating func scanVariable() -> Bool {
        guard language == .shell, units[i] == 0x24, let close = variableEnd(at: i) else { return false }
        add(.operator, i, close)
        i = close
        return true
    }

    // MARK: YAML keys

    /// `key:` at the start of a line (after `- ` marks): the key is a keyword, a `---` is an operator.
    private mutating func scanYAMLKey() -> Bool {
        guard language == .yaml else { return false }
        let ch = units[i]
        if atKeyStart, ch == 0x2D {
            if at(i + 1) == nil || at(i + 1) == 0x20 {
                add(.operator, i, i + 1)
                i += 1
                keepKeyStart = true
                return true
            }
            if at(i + 1) == 0x2D, at(i + 2) == 0x2D, i == lo, at(i + 3) == nil || at(i + 3) == 0x20 {
                add(.operator, i, i + 3)
                i += 3
                return true
            }
        }
        guard atKeyStart, ch != 0x22, ch != 0x27, ch != 0x23, ch != 0x7B, ch != 0x5B else {
            return scanQuotedYAMLKey()
        }
        var j = i
        while j < hi {
            let unit = units[j]
            if unit == 0x3A, at(j + 1) == nil || at(j + 1) == 0x20 { break }
            if unit == 0x23, isSpace(at(j - 1)) { return false }
            j += 1
        }
        guard j < hi else { return false }
        var stop = j
        while stop > i, units[stop - 1] == 0x20 || units[stop - 1] == 0x09 { stop -= 1 }
        add(.keyword, i, stop)
        i = j + 1
        atKeyStart = false
        return true
    }

    /// A quoted key (`"a b": 1`) is a string like in JSON, but a keyword when a `:` follows.
    private mutating func scanQuotedYAMLKey() -> Bool {
        guard atKeyStart, units[i] == 0x22 || units[i] == 0x27 else { return false }
        let quote = units[i]
        var j = i + 1
        while j < hi, units[j] != quote {
            j += (units[j] == 0x5C && quote == 0x22) ? 2 : 1
        }
        guard j < hi, at(j + 1) == 0x3A, at(j + 2) == nil || at(j + 2) == 0x20 else { return false }
        add(.keyword, i, j + 1)
        i = j + 2
        atKeyStart = false
        return true
    }

    // MARK: Numbers, words, operators

    private mutating func scanNumber() -> Bool {
        let ch = units[i]
        let negative = ch == 0x2D && Self.isDigit(at(i + 1)) && language != .shell && !isIdent(at(i - 1))
        guard Self.isDigit(ch) || negative else { return false }
        // A word that goes on with letters (`2fa`, `1-2`) is not a number, except for the forms of one.
        var j = i + (negative ? 1 : 0)
        let hex = units[j] == 0x30 && (at(j + 1) == 0x78 || at(j + 1) == 0x58)
        if hex { j += 2 }
        while let unit = at(j) {
            let digit = Self.isDigit(unit)
            let hexDigit = hex && ((unit >= 0x41 && unit <= 0x46) || (unit >= 0x61 && unit <= 0x66))
            if digit || hexDigit || unit == 0x5F {
                j += 1
            } else if unit == 0x27, language == .clang, Self.isHexDigit(at(j + 1), hex: hex) {
                // A digit separator of C++ (`1'000`).
                j += 1
            } else if unit == 0x2E, Self.isDigit(at(j + 1)), !hex {
                j += 1
            } else if unit == 0x65 || unit == 0x45, !hex, Self.isDigit(at(j + 1)) || isSigned(at(j + 1), at(j + 2)) {
                j += 2
            } else {
                break
            }
        }
        // BigInt `n` suffix.
        if language == .javascript, at(j) == 0x6E { j += 1 }
        if rules.numberSuffix {
            while isIdent(at(j)) { j += 1 }
            if language == .css, at(j) == 0x25 { j += 1 }
        }
        if isIdent(at(j)) {
            // A word like `2fa` or `3d`: not a number, skip it whole.
            while isIdent(at(j)) { j += 1 }
            i = j
            return true
        }
        add(.number, i, j)
        i = j
        return true
    }

    private func isSigned(_ sign: UInt16?, _ digit: UInt16?) -> Bool {
        (sign == 0x2B || sign == 0x2D) && Self.isDigit(digit)
    }

    private mutating func scanWord() -> Bool {
        guard isIdent(units[i]) else { return false }
        var j = i + 1
        while isIdent(at(j)) { j += 1 }
        if language == .css, isCSSProperty(endingAt: j) {
            add(.keyword, i, j)
        } else if j - i <= 16 {
            var word = String(decoding: units[i..<j], as: UTF16.self)
            if rules.caseInsensitive { word = word.lowercased() }
            if rules.keywords.contains(word), isKeywordPosition(at: i, end: j) { add(.keyword, i, j) }
        }
        i = j
        return true
    }

    /// A word followed by `: ` (or by `:` at the end of the line) is a property, unlike `a:hover`.
    private func isCSSProperty(endingAt end: Int) -> Bool {
        var j = end
        while at(j) == 0x20 || at(j) == 0x09 { j += 1 }
        return at(j) == 0x3A && isSpace(at(j + 1))
    }

    /// A keyword is a keyword unless it is a name that follows `.` (`obj.default`) or a key of an object.
    private func isKeywordPosition(at start: Int, end: Int) -> Bool {
        switch language {
        case .json, .yaml, .shell, .html, .css: break
        default: if at(start - 1) == 0x2E { return false }
        }
        if language == .shell, at(start - 1) == 0x2D { return false }
        return true
    }

    private mutating func scanOperator() -> Bool {
        guard rules.operators.contains(units[i]) else { return false }
        add(.operator, i, i + 1)
        i += 1
        return true
    }
}

extension CodeLineRun {
    // MARK: Markup and attributes

    /// HTML: the name of a tag (`<div`, `</div`, `<!DOCTYPE`) is a keyword, the name of an attribute (a word
    /// followed by `=`) an operator. The text between tags stays unstyled.
    private mutating func scanMarkup() -> Bool {
        let ch = units[i]
        if ch == 0x3C {
            if at(i + 1) == 0x21, at(i + 2) == 0x2D, at(i + 3) == 0x2D {
                closeMarkupComment(opening: i, from: i + 4)
                return true
            }
            var start = i + 1
            if at(start) == 0x2F || at(start) == 0x21 { start += 1 }
            guard Self.isIdentStart(at(start)) else { return false }
            var end = start + 1
            while isIdent(at(end)) { end += 1 }
            add(.keyword, start, end)
            i = end
            inTag = true
            return true
        }
        if ch == 0x3E {
            inTag = false
            return false
        }
        guard isIdent(ch) else { return false }
        var end = i + 1
        while isIdent(at(end)) { end += 1 }
        if inTag, Self.isIdentStart(ch), at(end) == 0x3D { add(.operator, i, end) }
        i = end
        return true
    }

    /// `@Override`, `#include`, `@media`, `#fff`: a mark and the word after it are a keyword.
    private mutating func scanAttribute() -> Bool {
        guard rules.attributeMarks.contains(units[i]), isIdent(at(i + 1)) else { return false }
        var end = i + 2
        while isIdent(at(end)) { end += 1 }
        add(.keyword, i, end)
        i = end
        return true
    }
}
