import Foundation

// Minimal line-based tokenizer for the prototype. The real one lives in MarkdownKit.

enum Kind: UInt8 {
    case heading, headingMark, mark, bold, italic, strike, highlight, code, codeBlock, fenceMark
    case frontmatter, fmKey, link, tag, date, priority, taskBox, taskDoneText, taskCancelText
    case listMarker, quote, callout, comment, hanging
}

struct Span {
    var loc: Int
    var len: Int
    var kind: Kind
    var arg: Int = 0
}

/// Block state at the start of a line. Edits propagate until the state converges again.
enum BlockState: UInt8 {
    case docStart, normal, frontmatter, fence
}

enum Tokenizer {
    @inline(__always) private static func ch(_ s: Unicode.Scalar) -> UInt16 { UInt16(s.value) }
    private static let space = ch(" "), tab = ch("\t"), hash = ch("#"), dash = ch("-"), star = ch("*"), plus = ch("+")
    private static let gt = ch(">"), lb = ch("["), rb = ch("]"), bt = ch("`"), pct = ch("%"), tilde = ch("~")
    private static let eq = ch("="), at = ch("@"), bang = ch("!"), colon = ch(":"), dot = ch("."), under = ch("_")
    private static let slash = ch("/"), comma = ch(","), semi = ch(";"), rp = ch(")")

    @inline(__always) private static func isDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
    @inline(__always) private static func isHex(_ c: UInt16) -> Bool {
        isDigit(c) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102)
    }
    private static func isLetter(_ c: UInt16) -> Bool {
        if c < 128 { return (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
        guard let s = Unicode.Scalar(c) else { return false }
        return s.properties.isAlphabetic
    }

    static func tokenize(_ u: UnsafeBufferPointer<UInt16>, state: BlockState, spans: inout [Span]) -> BlockState {
        let n = u.count
        switch state {
        case .frontmatter:
            if (n == 3 && u[0] == dash && u[1] == dash && u[2] == dash) || (n == 3 && u[0] == dot && u[1] == dot && u[2] == dot) {
                spans.append(Span(loc: 0, len: n, kind: .frontmatter))
                return .normal
            }
            spans.append(Span(loc: 0, len: n, kind: .frontmatter))
            var i = 0
            while i < n, isLetter(u[i]) || isDigit(u[i]) || u[i] == dash || u[i] == under { i += 1 }
            if i > 0, i < n, u[i] == colon { spans.append(Span(loc: 0, len: i, kind: .fmKey)) }
            return .frontmatter
        case .fence:
            var ws = 0
            while ws < n, u[ws] == space { ws += 1 }
            if hasPrefix(u, at: ws, "```") || hasPrefix(u, at: ws, "~~~") {
                spans.append(Span(loc: 0, len: n, kind: .fenceMark))
                return .normal
            }
            spans.append(Span(loc: 0, len: n, kind: .codeBlock))
            return .fence
        case .docStart:
            if n == 3, u[0] == dash, u[1] == dash, u[2] == dash {
                spans.append(Span(loc: 0, len: n, kind: .frontmatter))
                return .frontmatter
            }
            return normalLine(u, spans: &spans)
        case .normal:
            return normalLine(u, spans: &spans)
        }
    }

    private static func hasPrefix(_ u: UnsafeBufferPointer<UInt16>, at i: Int, _ s: StaticString) -> Bool {
        let p = s.utf8Start
        let l = s.utf8CodeUnitCount
        if i + l > u.count { return false }
        for k in 0..<l where u[i + k] != UInt16(p[k]) { return false }
        return true
    }

    private static func normalLine(_ u: UnsafeBufferPointer<UInt16>, spans: inout [Span]) -> BlockState {
        let n = u.count
        if n == 0 { return .normal }
        var ws = 0
        while ws < n, u[ws] == space || u[ws] == tab { ws += 1 }
        if hasPrefix(u, at: ws, "```") || hasPrefix(u, at: ws, "~~~") {
            spans.append(Span(loc: 0, len: n, kind: .fenceMark))
            return .fence
        }
        var inlineStart = 0
        var listPos = ws
        if ws == 0, u[0] == hash {
            var h = 0
            while h < n, u[h] == hash { h += 1 }
            if h <= 6, h < n, u[h] == space {
                spans.append(Span(loc: 0, len: n, kind: .heading, arg: h))
                spans.append(Span(loc: 0, len: h, kind: .headingMark))
                inlineScan(u, from: h + 1, spans: &spans)
                return .normal
            }
        } else if ws < n, u[ws] == gt {
            spans.append(Span(loc: ws, len: 1, kind: .quote))
            var p = ws + 1
            if p < n, u[p] == space { p += 1 }
            if hasPrefix(u, at: p, "[!") {
                var e = p + 2
                while e < n, u[e] != rb { e += 1 }
                if e < n { spans.append(Span(loc: p, len: e - p + 1, kind: .callout)) }
            }
            inlineStart = p
            listPos = p
        }
        // list / task
        var m = listPos
        var isList = false
        if m < n, u[m] == dash || u[m] == star || u[m] == plus {
            m += 1
            isList = m < n && u[m] == space
        } else {
            var d = m
            while d < n, isDigit(u[d]) { d += 1 }
            // CommonMark: at most 9 digits
            if d > m, d - m <= 9, d < n, u[d] == dot { m = d + 1; isList = m < n && u[m] == space }
        }
        if isList {
            spans.append(Span(loc: listPos, len: m - listPos, kind: .listMarker))
            let prefix = m + 1
            spans.append(Span(loc: 0, len: n, kind: .hanging, arg: prefix))
            inlineStart = prefix
            if prefix + 2 < n, u[prefix] == lb, u[prefix + 2] == rb, prefix + 3 == n || u[prefix + 3] == space {
                let s = u[prefix + 1]
                var st = -1
                if s == space { st = 0 } else if s == at { st = 1 } else if s == ch("x") || s == ch("X") { st = 2 } else if s == dash { st = 3 }
                if st >= 0 {
                    spans.append(Span(loc: prefix, len: 3, kind: .taskBox, arg: st))
                    inlineStart = min(n, prefix + 4)
                    inlineScan(u, from: inlineStart, spans: &spans)
                    if st == 2 { spans.append(Span(loc: inlineStart, len: n - inlineStart, kind: .taskDoneText)) }
                    if st == 3 { spans.append(Span(loc: inlineStart, len: n - inlineStart, kind: .taskCancelText)) }
                    return .normal
                }
            }
        }
        inlineScan(u, from: inlineStart, spans: &spans)
        return .normal
    }

    private static func find(_ u: UnsafeBufferPointer<UInt16>, _ a: UInt16, _ b: UInt16?, from: Int) -> Int? {
        var i = from
        let n = u.count
        while i < n {
            if u[i] == a, b == nil || (i + 1 < n && u[i + 1] == b!) { return i }
            i += 1
        }
        return nil
    }

    private static func inlineScan(_ u: UnsafeBufferPointer<UInt16>, from: Int, spans: inout [Span]) {
        let n = u.count
        var i = from
        while i < n {
            let c = u[i]
            switch c {
            case bt:
                if let j = find(u, bt, nil, from: i + 1), j > i + 1 {
                    spans.append(Span(loc: i, len: j - i + 1, kind: .code)); i = j + 1; continue
                }
            case pct:
                if i + 1 < n, u[i + 1] == pct, let j = find(u, pct, pct, from: i + 2) {
                    spans.append(Span(loc: i, len: j - i + 2, kind: .comment)); i = j + 2; continue
                }
            case bang, lb:
                let s = c == bang ? i + 1 : i
                if s + 1 < n, u[s] == lb, u[s + 1] == lb, let j = find(u, rb, rb, from: s + 2), j > s + 2 {
                    spans.append(Span(loc: i, len: j - i + 2, kind: .link)); i = j + 2; continue
                }
                if c == bang {
                    // priority: standalone !, !!, !!!
                    var e = i
                    while e < n, u[e] == bang { e += 1 }
                    let before = i == 0 || u[i - 1] == space
                    let after = e == n || u[e] == space
                    if before, after, e - i <= 3 {
                        spans.append(Span(loc: i, len: e - i, kind: .priority, arg: e - i)); i = e; continue
                    }
                    i = e; continue
                }
            case star:
                if i + 1 < n, u[i + 1] == star, let j = find(u, star, star, from: i + 2), j > i + 2 {
                    spans.append(Span(loc: i, len: j - i + 2, kind: .bold))
                    spans.append(Span(loc: i, len: 2, kind: .mark)); spans.append(Span(loc: j, len: 2, kind: .mark))
                    i = j + 2; continue
                }
                if i + 1 < n, u[i + 1] != space, u[i + 1] != star, let j = find(u, star, nil, from: i + 1), j > i + 1, u[j - 1] != space {
                    spans.append(Span(loc: i, len: j - i + 1, kind: .italic))
                    spans.append(Span(loc: i, len: 1, kind: .mark)); spans.append(Span(loc: j, len: 1, kind: .mark))
                    i = j + 1; continue
                }
            case tilde:
                if i + 1 < n, u[i + 1] == tilde, let j = find(u, tilde, tilde, from: i + 2), j > i + 2 {
                    spans.append(Span(loc: i, len: j - i + 2, kind: .strike)); i = j + 2; continue
                }
            case eq:
                if i + 1 < n, u[i + 1] == eq, let j = find(u, eq, eq, from: i + 2), j > i + 2 {
                    spans.append(Span(loc: i, len: j - i + 2, kind: .highlight)); i = j + 2; continue
                }
            case hash:
                if let e = tagEnd(u, i) {
                    spans.append(Span(loc: i, len: e - i, kind: .tag)); i = e; continue
                }
            case at:
                if let e = dateEnd(u, i) {
                    spans.append(Span(loc: i, len: e - i, kind: .date)); i = e; continue
                }
            default: break
            }
            i += 1
        }
    }

    /// `#tag`: starts with a letter, preceded by start or whitespace/opening bracket, not a hex colour.
    private static func tagEnd(_ u: UnsafeBufferPointer<UInt16>, _ i: Int) -> Int? {
        let n = u.count
        if i > 0 {
            let p = u[i - 1]
            if !(p == space || p == tab || p == ch("(") || p == lb) { return nil }
        }
        guard i + 1 < n, isLetter(u[i + 1]) else { return nil }
        var e = i + 1
        while e < n, isLetter(u[e]) || isDigit(u[e]) || u[e] == dash || u[e] == under || u[e] == slash { e += 1 }
        let len = e - i - 1
        if len == 3 || len == 4 || len == 6 || len == 8 {
            var allHex = true, anyDigit = false
            for k in (i + 1)..<e {
                if !isHex(u[k]) { allHex = false; break }
                if isDigit(u[k]) { anyDigit = true }
            }
            if allHex, anyDigit { return nil }
        }
        return e
    }

    /// `@YYYY-MM-DD[ H:MM]` followed by end, space or `,;.)`.
    static func dateEnd(_ u: UnsafeBufferPointer<UInt16>, _ i: Int) -> Int? {
        let n = u.count
        guard i + 11 <= n else { return nil }
        for k in 1...4 where !isDigit(u[i + k]) { return nil }
        guard u[i + 5] == dash, isDigit(u[i + 6]), isDigit(u[i + 7]), u[i + 8] == dash, isDigit(u[i + 9]), isDigit(u[i + 10]) else { return nil }
        let e = i + 11
        // optional time, exactly one space
        if e + 1 < n, u[e] == space, isDigit(u[e + 1]) {
            var h = e + 1
            while h < n, isDigit(u[h]), h - (e + 1) < 2 { h += 1 }
            if h + 2 < n, u[h] == colon, isDigit(u[h + 1]), isDigit(u[h + 2]) {
                let after = h + 3
                if after == n || isBoundary(u[after]) { return after }
            }
        }
        if e == n || isBoundary(u[e]) { return e }
        return nil
    }

    private static func isBoundary(_ c: UInt16) -> Bool {
        c == space || c == comma || c == semi || c == dot || c == rp || c == tab
    }
}
