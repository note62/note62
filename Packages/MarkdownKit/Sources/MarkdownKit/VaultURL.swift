import Foundation

/// A destination in the scheme of the preview (`note62://vault/attachments/photo.png`). The renderer keeps such a
/// destination as it is and the preview serves the file of the vault it names (`PreviewSchemeHandler`), so a note
/// that writes one shows that file just like a relative path does.
public enum VaultURL {
    public struct Parts: Sendable, Equatable {
        /// The scheme and the authority as written (`note62://vault`).
        public var prefix: String
        /// The vault path the URL names: percent-decoded, without `.` and `..` (which cannot leave the root: they
        /// stop there, as in a browser), never starting with `/`.
        public var path: String
        /// The query and the fragment as written, with their first character (`?x`, `#page=2`), or empty.
        public var suffix: String
    }

    /// The parts of `written` when it names a file of the vault (also written without the scheme, `//vault/…`,
    /// as the page of the preview reads it), `nil` for anything else (another scheme or
    /// host, no path, a path the preview refuses: a backslash or a NUL character). The scheme and the host are read
    /// without regard to case, a user name and a port in the authority are ignored: reading more than the preview
    /// serves only protects more.
    public static func parts(of written: String) -> Parts? {
        // As the URL parser of the browser: the C0 controls and spaces around it go, a tab or a line break in it
        // is dropped (a percent-encoded one stays).
        var scalars = String.UnicodeScalarView(written.unicodeScalars.filter { !["\t", "\n", "\r"].contains($0) })
        while let first = scalars.first, first.value <= 0x20 { scalars.removeFirst() }
        while let last = scalars.last, last.value <= 0x20 { scalars.removeLast() }
        let destination = String(scalars)
        // A scheme-relative destination (`//vault/…`) is read against the page of the preview (`note62://app/…`).
        let schemeLength =
            destination.lowercased().hasPrefix("note62://") ? 9 : destination.hasPrefix("//") ? 2 : 0
        guard schemeLength > 0, destination.count > schemeLength else { return nil }
        let rest = destination.dropFirst(schemeLength)
        let authorityEnd = rest.firstIndex { $0 == "/" || $0 == "?" || $0 == "#" } ?? rest.endIndex
        var host = rest[..<authorityEnd]
        if let at = host.lastIndex(of: "@") { host = host[host.index(after: at)...] }
        if let colon = host.lastIndex(of: ":"), host[host.index(after: colon)...].allSatisfy(\.isASCIIDigit) {
            host = host[..<colon]
        }
        guard host.lowercased() == "vault" else { return nil }
        let tail = rest[authorityEnd...]
        let pathEnd = tail.firstIndex { $0 == "?" || $0 == "#" } ?? tail.endIndex
        let raw = String(tail[..<pathEnd])
        let decoded = raw.removingPercentEncoding ?? raw
        guard !decoded.contains("\u{0}"), !decoded.contains("\\") else { return nil }
        var segments: [Substring] = []
        for segment in decoded.split(separator: "/", omittingEmptySubsequences: true) {
            switch segment {
            case ".": continue
            case "..": _ = segments.popLast()
            default: segments.append(segment)
            }
        }
        guard !segments.isEmpty else { return nil }
        let prefix = String(destination.prefix(schemeLength)) + rest[..<authorityEnd]
        return Parts(prefix: prefix, path: segments.joined(separator: "/"), suffix: String(tail[pathEnd...]))
    }
}

extension VaultURL {
    /// `text` decoded as an HTML parser decodes the value of an attribute, and where each decoded UTF-16 unit stands in
    /// the text as written (a reference is one or more units that all stand for the whole reference).
    public struct DecodedHTML: Sendable, Equatable {
        public var units: [UInt16]
        /// For each unit, the UTF-16 range it was read from.
        public var sources: [Range<Int>]
    }

    /// The character references of an attribute value (`&amp;`, `&#38;`, `&#x26;`, `&colon;`, any name of the table of
    /// the renderer) are decoded, and so are the ones HTML accepts without the `;`: a number (`&#58`) and `&amp`,
    /// `&lt`, `&gt`, `&quot` (not before a letter, a digit or `=`). Backslashes are not escapes there. A reference that
    /// is not valid stays as written.
    public static func decodingHTMLReferences(_ units: [UInt16]) -> DecodedHTML {
        var scalars: [Unicode.Scalar] = []
        var offsets: [Int] = []  // UTF-16 offset of each scalar, and the end
        var at = 0
        for scalar in String(decoding: units, as: UTF16.self).unicodeScalars {
            scalars.append(scalar)
            offsets.append(at)
            at += scalar.utf16.count
        }
        offsets.append(at)
        var result = DecodedHTML(units: [], sources: [])
        var i = 0
        while i < scalars.count {
            var text = String(scalars[i])
            var end = i + 1
            if scalars[i] == "&", let reference = reference(in: scalars[...], at: i) {
                (text, end) = reference
            }
            for unit in text.utf16 {
                result.units.append(unit)
                result.sources.append(offsets[i]..<offsets[end])
            }
            i = end
        }
        return result
    }

    /// `text` as an HTML parser reads the value of an attribute.
    public static func decodingHTMLReferences(_ text: String) -> String {
        String(decoding: decodingHTMLReferences(Array(text.utf16)).units, as: UTF16.self)
    }

    /// `text` as a Markdown destination reads it: backslash escapes and character references.
    public static func unescapingMarkdown(_ text: String) -> String {
        LinkParsing.unescape(Array(text.unicodeScalars)[...])
    }

    private static func reference(in scalars: ArraySlice<Unicode.Scalar>, at start: Int) -> (String, Int)? {
        if let numeric = numericReference(in: scalars, at: start) { return numeric }
        if let reference = LinkParsing.characterReference(in: scalars, at: start) { return reference }
        return legacyReference(in: scalars, at: start)
    }

    /// `&#58;`, `&#x3a;` and, as HTML does, without the `;`.
    private static func numericReference(in scalars: ArraySlice<Unicode.Scalar>, at start: Int) -> (String, Int)? {
        var position = start + 2
        guard position < scalars.endIndex, scalars[start + 1] == "#" else { return nil }
        let hex = scalars[position] == "x" || scalars[position] == "X"
        if hex { position += 1 }
        let digitsStart = position
        var value: UInt32 = 0
        // Every digit is read (as HTML does); a value past the last code point stays past it.
        while position < scalars.endIndex {
            guard let digit = Character(scalars[position]).hexDigitValue, hex || digit < 10 else { break }
            value = min(value * (hex ? 16 : 10) + UInt32(digit), 0x11_0000)
            position += 1
        }
        guard position > digitsStart else { return nil }
        let end = position < scalars.endIndex && scalars[position] == ";" ? position + 1 : position
        // A value HTML replaces (0, a surrogate, past the last code point) is the replacement character, one of
        // the C1 controls is the character of Windows-1252 that HTML reads instead.
        if let replaced = c1Replacements[value] { value = replaced }
        let scalar = Unicode.Scalar(value) ?? "\u{FFFD}"
        return (String(Character(value == 0 ? "\u{FFFD}" : scalar)), end)
    }

    /// The numeric references HTML reads as another character (the table of the HTML parser).
    private static let c1Replacements: [UInt32: UInt32] = [
        0x80: 0x20AC, 0x82: 0x201A, 0x83: 0x0192, 0x84: 0x201E, 0x85: 0x2026, 0x86: 0x2020, 0x87: 0x2021,
        0x88: 0x02C6, 0x89: 0x2030, 0x8A: 0x0160, 0x8B: 0x2039, 0x8C: 0x0152, 0x8E: 0x017D, 0x91: 0x2018,
        0x92: 0x2019, 0x93: 0x201C, 0x94: 0x201D, 0x95: 0x2022, 0x96: 0x2013, 0x97: 0x2014, 0x98: 0x02DC,
        0x99: 0x2122, 0x9A: 0x0161, 0x9B: 0x203A, 0x9C: 0x0153, 0x9E: 0x017E, 0x9F: 0x0178,
    ]

    /// The names HTML reads without the `;` (the legacy entries of its table of named references), the longest that
    /// stands at `start`; in an attribute a name that goes on with a letter, a digit or `=` is not a reference
    /// (`&ampx`, `&copy=`).
    private static func legacyReference(in scalars: ArraySlice<Unicode.Scalar>, at start: Int) -> (String, Int)? {
        var name = ""
        var found: (String, Int)?
        var position = start + 1
        while position < scalars.endIndex, position - start <= legacyNameMaxLength, isNameUnit(scalars[position]) {
            name.unicodeScalars.append(scalars[position])
            position += 1
            if let value = legacyNames[name], let scalar = Unicode.Scalar(value) { found = (String(scalar), position) }
        }
        guard let (text, end) = found else { return nil }
        if end < scalars.endIndex, scalars[end] == "=" || isNameUnit(scalars[end]) { return nil }
        return (text, end)
    }

    private static func isNameUnit(_ scalar: Unicode.Scalar) -> Bool {
        scalar.isASCII && (scalar.properties.isAlphabetic || ("0"..."9").contains(scalar))
    }

    private static let legacyNameMaxLength = 6

    /// The named references HTML reads without the `;`, by name (from the table of the HTML standard).
    private static let legacyNames: [String: UInt32] = [
        "AElig": 0xC6, "AMP": 0x26, "Aacute": 0xC1, "Acirc": 0xC2, "Agrave": 0xC0, "Aring": 0xC5, "Atilde": 0xC3,
        "Auml": 0xC4, "COPY": 0xA9, "Ccedil": 0xC7, "ETH": 0xD0, "Eacute": 0xC9, "Ecirc": 0xCA, "Egrave": 0xC8,
        "Euml": 0xCB, "GT": 0x3E, "Iacute": 0xCD, "Icirc": 0xCE, "Igrave": 0xCC, "Iuml": 0xCF, "LT": 0x3C,
        "Ntilde": 0xD1, "Oacute": 0xD3, "Ocirc": 0xD4, "Ograve": 0xD2, "Oslash": 0xD8, "Otilde": 0xD5, "Ouml": 0xD6,
        "QUOT": 0x22, "REG": 0xAE, "THORN": 0xDE, "Uacute": 0xDA, "Ucirc": 0xDB, "Ugrave": 0xD9, "Uuml": 0xDC,
        "Yacute": 0xDD, "aacute": 0xE1, "acirc": 0xE2, "acute": 0xB4, "aelig": 0xE6, "agrave": 0xE0, "amp": 0x26,
        "aring": 0xE5, "atilde": 0xE3, "auml": 0xE4, "brvbar": 0xA6, "ccedil": 0xE7, "cedil": 0xB8, "cent": 0xA2,
        "copy": 0xA9, "curren": 0xA4, "deg": 0xB0, "divide": 0xF7, "eacute": 0xE9, "ecirc": 0xEA, "egrave": 0xE8,
        "eth": 0xF0, "euml": 0xEB, "frac12": 0xBD, "frac14": 0xBC, "frac34": 0xBE, "gt": 0x3E, "iacute": 0xED,
        "icirc": 0xEE, "iexcl": 0xA1, "igrave": 0xEC, "iquest": 0xBF, "iuml": 0xEF, "laquo": 0xAB, "lt": 0x3C,
        "macr": 0xAF, "micro": 0xB5, "middot": 0xB7, "nbsp": 0xA0, "not": 0xAC, "ntilde": 0xF1, "oacute": 0xF3,
        "ocirc": 0xF4, "ograve": 0xF2, "ordf": 0xAA, "ordm": 0xBA, "oslash": 0xF8, "otilde": 0xF5, "ouml": 0xF6,
        "para": 0xB6, "plusmn": 0xB1, "pound": 0xA3, "quot": 0x22, "raquo": 0xBB, "reg": 0xAE, "sect": 0xA7,
        "shy": 0xAD, "sup1": 0xB9, "sup2": 0xB2, "sup3": 0xB3, "szlig": 0xDF, "thorn": 0xFE, "times": 0xD7,
        "uacute": 0xFA, "ucirc": 0xFB, "ugrave": 0xF9, "uml": 0xA8, "uuml": 0xFC, "yacute": 0xFD, "yen": 0xA5,
        "yuml": 0xFF,
    ]
}

extension Character {
    fileprivate var isASCIIDigit: Bool { isASCII && isNumber }
}
