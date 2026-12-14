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
        while position < scalars.endIndex, position - digitsStart < 8 {
            guard let digit = Character(scalars[position]).hexDigitValue, hex || digit < 10 else { break }
            value = value * (hex ? 16 : 10) + UInt32(digit)
            position += 1
        }
        guard position > digitsStart else { return nil }
        let end = position < scalars.endIndex && scalars[position] == ";" ? position + 1 : position
        // A value HTML replaces (0, a surrogate, past the last code point) is the replacement character.
        let scalar = Unicode.Scalar(value) ?? "\u{FFFD}"
        return (String(Character(value == 0 ? "\u{FFFD}" : scalar)), end)
    }

    private static func legacyReference(in scalars: ArraySlice<Unicode.Scalar>, at start: Int) -> (String, Int)? {
        let names: [(String, String)] = [("amp", "&"), ("lt", "<"), ("gt", ">"), ("quot", "\"")]
        for (name, text) in names {
            let end = start + 1 + name.unicodeScalars.count
            guard end <= scalars.endIndex, Array(scalars[(start + 1)..<end]).elementsEqual(name.unicodeScalars)
            else { continue }
            // In an attribute a name that goes on with a letter, a digit or `=` is not a reference (`&ampx`).
            if end < scalars.endIndex, scalars[end].properties.isAlphabetic || scalars[end] == "=" { return nil }
            if end < scalars.endIndex, ("0"..."9").contains(scalars[end]) { return nil }
            return (text, end)
        }
        return nil
    }
}

extension Character {
    fileprivate var isASCIIDigit: Bool { isASCII && isNumber }
}
