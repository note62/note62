import Foundation

/// Scans one line of a diagram source into tokens (docs/03). Light on purpose: no parser, no state but the
/// block comment that goes on to the next line. What it does not know stays unstyled and never changes how the
/// rest of the line is read.
struct DiagramLineScanner: Sendable {
    let language: DiagramLanguage
    private let rules: DiagramRules

    init(language: DiagramLanguage) {
        self.language = language
        rules = DiagramRules.rules(for: language)
    }

    /// The tokens of `units[lo..<end]`, a line with its terminator (if it has one), at `base` + their index.
    /// `inComment`: the line starts inside a block comment. `continues`: it ends inside one.
    func scan(
        _ units: [UInt16], from lo: Int, to end: Int, inComment: Bool, base: Int = 0
    ) -> (tokens: [DiagramToken], continues: Bool) {
        var run = DiagramLineRun(units: units, lo: lo, end: end, language: language, rules: rules, base: base)
        run.scanLine(inComment: inComment)
        return (run.tokens, run.openComment)
    }
}

/// The state of the scan of one line.
struct DiagramLineRun {
    let units: [UInt16]
    let lo: Int
    let end: Int
    /// The end of the text of the line, before the terminator.
    let hi: Int
    let language: DiagramLanguage
    let rules: DiagramRules
    let base: Int
    var i: Int
    var tokens: [DiagramToken] = []
    var openComment = false
    /// Nothing but spaces so far.
    var atLineStart = true
    /// An arrow or an edge was seen: a `:` after it starts the text of a message.
    var seenOperator = false
    var wordCount = 0
    var firstWord = ""
    /// The units the scans of labels read so far, and what they may read on this line: a few times its length.
    var labelSteps = 0
    let labelBudget: Int
    /// The end of the last run of `< > ~` without a line in it: no arrow starts inside it, so it is not read again.
    var arrowlessUntil = 0
    /// Where a PlantUML `[` found no `]` up to the end of the line: no later `[` finds one either.
    var noBracketFrom = Int.max

    init(units: [UInt16], lo: Int, end: Int, language: DiagramLanguage, rules: DiagramRules, base: Int) {
        self.units = units
        self.lo = lo
        self.end = end
        self.language = language
        self.rules = rules
        self.base = base
        var hi = end
        if hi > lo, units[hi - 1] == 0x0A { hi -= 1 }
        if hi > lo, units[hi - 1] == 0x0D { hi -= 1 }
        self.hi = hi
        labelBudget = 4 * (hi - lo) + 256
        i = lo
    }

    mutating func scanLine(inComment: Bool) {
        if inComment { closeBlockComment(from: lo) }
        while i < hi { step() }
    }

    private mutating func step() {
        let ch = units[i]
        if ch == 0x20 || ch == 0x09 {
            i += 1
            return
        }
        let handled =
            scanComment() || scanString() || scanDirective() || scanLabel() || scanColon() || scanArrow()
            || scanNumber() || scanWord()
        if !handled { i += 1 }
        atLineStart = false
    }

    // MARK: Helpers

    mutating func add(_ kind: DiagramTokenKind, _ from: Int, _ to: Int, continues: Bool = false) {
        guard from < to else { return }
        tokens.append(DiagramToken(kind: kind, range: (from + base)..<(to + base), continues: continues))
    }

    func at(_ index: Int) -> UInt16? { index >= lo && index < hi ? units[index] : nil }

    func isIdent(_ ch: UInt16?) -> Bool {
        guard let ch else { return false }
        let letter = (ch >= 0x41 && ch <= 0x5A) || (ch >= 0x61 && ch <= 0x7A)
        return letter || (ch >= 0x30 && ch <= 0x39) || ch == 0x5F || ch > 0x7F
    }

    func isDigit(_ ch: UInt16?) -> Bool { ch.map { $0 >= 0x30 && $0 <= 0x39 } ?? false }

    func index(of ch: UInt16, from start: Int) -> Int? {
        var j = start
        while j < hi {
            if units[j] == ch { return j }
            j += 1
        }
        return nil
    }

    func text(_ from: Int, _ to: Int) -> String {
        String(decoding: units[from..<to], as: UTF16.self).lowercased()
    }

    // MARK: Comments

    /// A block comment that closes with `first` `second`, searched from `start`.
    mutating func closeBlockComment(from start: Int) {
        let closer = language == .plantuml ? (UInt16(0x27), UInt16(0x2F)) : (UInt16(0x2A), UInt16(0x2F))
        var j = start
        while j + 1 < hi {
            if units[j] == closer.0, units[j + 1] == closer.1 {
                add(.comment, start, j + 2)
                i = j + 2
                return
            }
            j += 1
        }
        add(.comment, start, end, continues: true)
        openComment = true
        i = hi
    }

    mutating func scanComment() -> Bool {
        switch language {
        case .mermaid: scanMermaidComment()
        case .plantuml: scanPlantUMLComment()
        case .graphviz: scanGraphvizComment()
        }
    }

    private mutating func lineComment() -> Bool {
        add(.comment, i, hi)
        i = hi
        return true
    }

    private mutating func scanMermaidComment() -> Bool {
        guard units[i] == 0x25, at(i + 1) == 0x25 else { return false }
        guard at(i + 2) == 0x7B else { return lineComment() }
        // `%%{init: …}%%` is a directive, not a comment.
        var j = i + 3
        var close = hi
        while j + 2 < hi {
            if units[j] == 0x7D, units[j + 1] == 0x25, units[j + 2] == 0x25 {
                close = j + 3
                break
            }
            j += 1
        }
        add(.keyword, i, close)
        i = close
        return true
    }

    private mutating func scanPlantUMLComment() -> Bool {
        if units[i] == 0x27, atLineStart { return lineComment() }
        guard units[i] == 0x2F, at(i + 1) == 0x27 else { return false }
        closeBlockComment(from: i + 2, opening: i)
        return true
    }

    private mutating func scanGraphvizComment() -> Bool {
        if units[i] == 0x23, atLineStart { return lineComment() }
        guard units[i] == 0x2F else { return false }
        if at(i + 1) == 0x2F { return lineComment() }
        guard at(i + 1) == 0x2A else { return false }
        closeBlockComment(from: i + 2, opening: i)
        return true
    }

    /// A block comment opened at `opening`: the token starts there.
    private mutating func closeBlockComment(from start: Int, opening: Int) {
        let before = tokens.count
        closeBlockComment(from: start)
        guard tokens.count > before else { return }
        let first = tokens[before]
        tokens[before] = DiagramToken(
            kind: .comment, range: (opening + base)..<first.range.upperBound, continues: first.continues)
    }
}
