// Index arithmetic over unit arrays reads best with short names.
// swiftlint:disable identifier_name

import Foundation

/// The destination of an inline link or image, read across lines.
public struct InlineDestination: Sendable, Hashable {
    /// The path as the model reports it for a link on one line: unescaped, percent-decoded, without `#fragment`. A
    /// destination in the scheme of the preview (``VaultURL``) or one that starts with `//` is kept whole, as written.
    public var target: String
    /// UTF-16 range of the destination as written (with the fragment, without the `<` `>` around it).
    public var range: Range<Int>
    /// The destination of an image (`![label](`): the `[` that the label closes follows a `!`.
    public var isImage = false
    /// The link is a real one that spans lines: an unescaped `[` that this `]` closes stands in the paragraph, and a line
    /// break lies between that `[` and the end of the link (its `)`, or the end of the definition). A link on one
    /// line is left to the model, which has it when it is one; the superset of this list (see
    /// `inlineDestinations`) is not: `[a] b](c.png)` is listed and is no link.
    public var spansLines = false
    /// UTF-16 offset of the `[` that the `]` before the destination closes, nil when none was found (see `spansLines`).
    public var labelStart: Int?
    /// UTF-16 offset where the link ends: its `)`, or the end of a definition (the title is between the destination
    /// and this).
    public var linkEnd = 0
}

extension MarkdownDocument {
    /// The destinations of the inline links and images (`](` ... `)`) and of the link reference definitions
    /// (`[label]: destination`) of a text that has line breaks, read as the
    /// renderer reads them (CommonMark), wherever the lines break: in the label (`![multi` / `line](a.png)`), between
    /// `(` and the destination, between the destination and the title, in the title and before `)`; the destination
    /// is plain or in `<...>`. The line-based model reports only a link that lies on one line, so this is what a
    /// link that spans lines needs; links on one line are listed again (the caller drops the ones the model has).
    ///
    /// It is a superset of what the renderer shows, never less: the label counts as open when any `[` stands in the
    /// paragraph before (a blank line ends the paragraph, so `![a`, blank line, `b](x.png)` is no link), brackets
    /// are not matched against each other, and an indented block of code is not recognised. What lies in fenced
    /// code or in a comment is left out. A text with no line break lists nothing: the model has every link.
    public var inlineDestinations: [InlineDestination] { inlineDestinations(includingExternal: false) }

    /// `inlineDestinations`; with `includingExternal` also the destinations of the internet (`https://…`), kept
    /// whole, as written (the remote images of a note, #967). The others only need the files of the vault.
    public func inlineDestinations(includingExternal: Bool) -> [InlineDestination] {
        let units = Array(text.utf16)
        guard units.contains(10) || units.contains(13) else { return [] }
        // Sorted and disjoint, so a position is looked up by moving along them once.
        let hidden = (codeBlocks.map(\.location.range) + comments.map(\.location.range)).sorted {
            $0.lowerBound < $1.lowerBound
        }
        let scan = MultilineScan(units, keepsExternal: includingExternal)
        // Line breaks before each unit, so that "is there a break between two positions" is a subtraction.
        var breaks = [Int32](repeating: 0, count: units.count + 1)
        for (position, unit) in units.enumerated() {
            breaks[position + 1] = breaks[position] + (unit == 10 || unit == 13 ? 1 : 0)
        }
        var result: [InlineDestination] = []
        var next = 0
        var labelOpen = false
        var lastOpen = 0
        // The unescaped `[` that are still open: the one a `]` closes tells an image (`![`) from a link.
        var openers: [Int] = []
        // The backslashes directly before `i`, counted along the scan: a unit after an odd number is escaped.
        var backslashes = 0
        for i in 0..<max(units.count - 1, 0) {
            let escaped = backslashes % 2 == 1
            backslashes = units[i] == 0x5C ? backslashes + 1 : 0
            if units[i] == 0x5B {
                labelOpen = true
                lastOpen = i
                if !escaped { openers.append(i) }
            }
            if scan.endsParagraph(at: i) {
                labelOpen = false
                openers.removeAll()
            }
            let closed = units[i] == 0x5D && !escaped ? openers.popLast() : nil
            guard labelOpen, units[i] == 0x5D, units[i + 1] == 0x28 || units[i + 1] == 0x3A else { continue }
            let isImage = units[i + 1] == 0x28 && closed.map { $0 > 0 && units[$0 - 1] == 0x21 } == true
            while next < hidden.count, hidden[next].upperBound <= i { next += 1 }
            if next < hidden.count, hidden[next].lowerBound <= i { continue }
            let found: MultilineScan.Found?
            if units[i + 1] == 0x28 {
                found = scan.destination(openingAt: i + 2)
            } else {
                // `[label]: destination`; `[^note]: text` is a footnote, not a link.
                found =
                    lastOpen + 1 < units.count && units[lastOpen + 1] == 0x5E
                    ? nil : scan.definitionDestination(openingAt: i + 2)
            }
            if let found {
                var destination = InlineDestination(target: found.target, range: found.range, isImage: isImage)
                destination.linkEnd = found.end
                if let opener = closed {
                    destination.labelStart = opener
                    destination.spansLines = breaks[min(found.end, units.count)] > breaks[opener]
                }
                result.append(destination)
            }
        }
        return result
    }
}

/// Reads the body of an inline link (`(` already passed) over UTF-16 units. Everything it asks about the text is
/// answered from tables built once in linear time, so a text full of `](` that never close is not scanned again
/// for each of them.
struct MultilineScan {
    /// A destination, and where its link or definition ends.
    struct Found {
        var target: String
        var range: Range<Int>
        var end: Int
    }

    private let units: [UInt16]
    private let scalars: Scalars
    private let index: LinkScanIndex
    /// First line break at or after `p` that is followed by a blank line, or `-1`.
    private var blankAfter: [Int32]
    /// First line break or unescaped `<` at or after `p` (what ends a `<destination>` early), or `n`.
    private var angleStop: [Int32]

    /// An external destination (`https://…`) is kept whole instead of being left out.
    private let keepsExternal: Bool

    init(_ units: [UInt16], keepsExternal: Bool = false) {
        self.keepsExternal = keepsExternal
        self.units = units
        let n = units.count
        // One scalar per UTF-16 unit, so that an index is an offset; half of a surrogate pair is never structural.
        scalars = units.map { Unicode.Scalar($0) ?? "\u{FFFD}" }
        index = LinkScanIndex(scalars)
        blankAfter = [Int32](repeating: -1, count: n + 1)
        angleStop = [Int32](repeating: Int32(n), count: n + 1)
        var escaped = [Bool](repeating: false, count: n + 1)
        var p = 0
        while p < n {
            if units[p] == 0x5C { escaped[p + 1] = true; p += 2 } else { p += 1 }
        }
        for p in stride(from: n - 1, through: 0, by: -1) {
            blankAfter[p] = blankAfter[p + 1]
            let u = units[p]
            if Self.isBreak(u), !(u == 13 && p + 1 < n && units[p + 1] == 10) {
                var q = p + 1
                while q < n, Self.isSpace(units[q]) || units[q] == 0x3E { q += 1 }
                if q >= n || Self.isBreak(units[q]) { blankAfter[p] = Int32(p) }
            }
            angleStop[p] = Self.isBreak(u) || (u == 0x3C && !escaped[p]) ? Int32(p) : angleStop[p + 1]
        }
        tick(4 * n)
    }

    /// Whether the line break at `p` is followed by a blank line: the paragraph ends there.
    func endsParagraph(at p: Int) -> Bool { blankAfter[p] == Int32(p) }

    private static func isSpace(_ u: UInt16) -> Bool { u == 0x20 || u == 0x09 }
    private static func isBreak(_ u: UInt16) -> Bool { u == 10 || u == 13 }

    /// Skips spaces, tabs and line breaks; the markers of a quote (`>`) at the start of a line count as white
    /// space. Returns nil when a blank line is crossed (the paragraph ends there).
    private func skipWhite(_ from: Int) -> Int? {
        var p = from
        while p < units.count {
            tick()
            if Self.isSpace(units[p]) {
                p += 1
            } else if Self.isBreak(units[p]) {
                if units[p] == 13, p + 1 < units.count, units[p + 1] == 10 { p += 1 }
                p += 1
                var q = p
                while q < units.count, Self.isSpace(units[q]) || units[q] == 0x3E { q += 1 }
                if q >= units.count || Self.isBreak(units[q]) { return nil }
                p = q
            } else {
                break
            }
        }
        return p
    }

    /// The destination that starts after the white space at `start`, plain or in `<...>`: its range and where it ends.
    private func destinationRange(from start: Int) -> (range: Range<Int>, end: Int)? {
        guard let first = skipWhite(start), first < units.count else { return nil }
        if units[first] == 0x3C {
            guard let close = index.next(scalars, ">", from: first + 1), Int(angleStop[first + 1]) >= close else {
                return nil
            }
            return ((first + 1)..<close, close + 1)
        }
        guard let end = index.plainDestinationEnd(scalars, first), end > first else { return nil }
        return (first..<end, end)
    }

    /// The path a destination written at `range` names, nil for an empty or an external one. A destination in the
    /// scheme of the preview (``VaultURL``) is a file of the vault: it is kept whole, as written; so is one that
    /// starts with `//`, which the preview shows as a path of the vault for an image (the caller tells them apart).
    private func target(of range: Range<Int>) -> String? {
        guard !range.isEmpty else { return nil }
        let raw = LinkParsing.unescape(Array(String(decoding: units[range], as: UTF16.self).unicodeScalars)[...])
        if raw.hasPrefix("//") { return raw }
        if LinkParsing.isExternal(raw) { return keepsExternal || VaultURL.parts(of: raw) != nil ? raw : nil }
        return LinkParsing.split(destination: raw).path
    }

    /// The destination of the inline link whose `(` ends just before `start`: white space, destination, white space,
    /// an optional title, white space, `)`; each white space may hold a line break (not a blank line).
    func destination(openingAt start: Int) -> Found? {
        guard let found = destinationRange(from: start),
            let following = skipWhite(found.end), following < units.count
        else { return nil }
        var close = following
        if units[following] != 0x29 {
            // A title needs white space before it.
            guard following > found.end, let end = titleEnd(from: following),
                let beyond = skipWhite(end), beyond < units.count, units[beyond] == 0x29
            else { return nil }
            close = beyond
        }
        return target(of: found.range).map { Found(target: $0, range: found.range, end: close) }
    }

    /// The destination of the link reference definition whose `:` ends just before `start`: the destination (on the
    /// same line or the next), then the end of the line, or a title that is closed and followed by nothing else.
    /// A title that is not valid makes the whole line no definition, as in CommonMark.
    func definitionDestination(openingAt start: Int) -> Found? {
        guard let found = destinationRange(from: start) else { return nil }
        var p = found.end
        while p < units.count, Self.isSpace(units[p]) { p += 1 }
        if p < units.count, !Self.isBreak(units[p]) {
            guard p > found.end, let end = titleEnd(from: p) else { return nil }
            p = end
            while p < units.count, Self.isSpace(units[p]) { p += 1 }
            guard p >= units.count || Self.isBreak(units[p]) else { return nil }
        }
        return target(of: found.range).map { Found(target: $0, range: found.range, end: p) }
    }

    /// The position after the title that starts at `start` (`"..."`, `'...'`, `(...)`), nil when it is not closed
    /// before a blank line.
    private func titleEnd(from start: Int) -> Int? {
        let close: Unicode.Scalar
        switch units[start] {
        case 0x22: close = "\""
        case 0x27: close = "'"
        case 0x28: close = ")"
        default: return nil
        }
        guard let end = index.next(scalars, close, from: start + 1) else { return nil }
        if close == ")", let open = index.next(scalars, "(", from: start + 1), open < end { return nil }
        let blank = blankAfter[start]
        if blank >= 0, Int(blank) < end { return nil }
        return end + 1
    }
}

// swiftlint:enable identifier_name
