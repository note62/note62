import Foundation

/// Splitting the text of links into the parts of docs/02. Works on the pieces the tokenizer found.
enum LinkParsing {
    /// `Note#Heading`, `Note#^id`, `doc.pdf#page=3`.
    struct Fragment {
        var heading: String?
        var blockID: String?
        var page: Int?
    }

    /// The text after `|` and the size of an embed.
    struct Alias {
        var text: String?
        var width: Int?
        var height: Int?
    }

    static func fragment(_ raw: String, allowPage: Bool) -> Fragment {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return Fragment() }
        if text.hasPrefix("^") {
            let id = text.dropFirst().trimmingCharacters(in: .whitespaces)
            return Fragment(blockID: id.isEmpty ? nil : id)
        }
        if allowPage, let page = pageNumber(text) { return Fragment(page: page) }
        return Fragment(heading: text)
    }

    /// `page=3` (also `page=3&zoom=…`), 1 or more.
    private static func pageNumber(_ text: String) -> Int? {
        guard text.lowercased().hasPrefix("page=") else { return nil }
        let rest = text.dropFirst(5)
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 6, let page = Int(digits), page >= 1 else { return nil }
        let tail = rest.dropFirst(digits.count)
        return tail.isEmpty || tail.hasPrefix("&") ? page : nil
    }

    /// `300` or `300x200` (the size of an embed).
    static func size(_ text: String) -> (width: Int, height: Int?)? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(
            separator: "x", maxSplits: 1, omittingEmptySubsequences: false)
        func number(_ part: Substring) -> Int? {
            guard !part.isEmpty, part.count <= 6, part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            return Int(part)
        }
        guard let first = parts.first.flatMap(number) else { return nil }
        if parts.count == 1 { return (first, nil) }
        guard let height = number(parts[1]) else { return nil }
        return (first, height)
    }

    /// The text after `|` of a wikilink; for an embed a trailing size (`![[a.png|alt|300]]`) is taken out.
    static func aliasAndSize(_ alias: String, isEmbed: Bool) -> Alias {
        var text = alias
        var dimensions: (width: Int, height: Int?)?
        if isEmbed {
            let pieces = alias.split(separator: "|", omittingEmptySubsequences: false)
            if let last = pieces.last, let found = size(String(last)) {
                dimensions = found
                text = pieces.dropLast().joined(separator: "|")
            }
        }
        text = text.trimmingCharacters(in: .whitespaces)
        return Alias(text: text.isEmpty ? nil : text, width: dimensions?.width, height: dimensions?.height)
    }

    /// The backslash escapes and the character references of a destination or a title, decoded in one pass as the
    /// renderer does: `\(` is `(`, `&amp;` is `&`, `&#38;` and `&#x26;` are `&`; a backslash before anything else
    /// stays, and so does a reference that is not valid (an unknown name, a code that is not allowed).
    static func unescape(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
        var result = String.UnicodeScalarView()
        var i = scalars.startIndex
        while i < scalars.endIndex {
            if scalars[i] == "\\", i + 1 < scalars.endIndex, isASCIIPunctuation(scalars[i + 1]) {
                result.append(scalars[i + 1])
                i += 2
            } else if scalars[i] == "&", let reference = characterReference(in: scalars, at: i) {
                result.append(contentsOf: reference.text.unicodeScalars)
                i = reference.end
            } else {
                result.append(scalars[i])
                i += 1
            }
        }
        return String(result)
    }

    /// The longest reference between `&` and `;` (the longest name has 31 characters; a number has up to 8 digits).
    private static let maxReferenceLength = 33

    /// The character reference (`&name;`, `&#123;`, `&#x1F;`) that starts at `start`, and where it ends.
    private static func characterReference(
        in scalars: ArraySlice<Unicode.Scalar>, at start: Int
    ) -> (text: String, end: Int)? {
        // Only the window a reference can fit in is searched: an `&` with no `;` near it must not read to the end of
        // the text (a destination full of them would take quadratic time).
        let window = scalars[start..<min(scalars.endIndex, start + maxReferenceLength + 1)]
        tick(window.count)
        guard let close = window.firstIndex(of: ";"), close - start >= 3 else { return nil }
        let body = scalars[(start + 1)..<close]
        guard let first = body.first, first == "#" || isASCIILetter(first),
            body.allSatisfy({ isASCIILetter($0) || isASCIIDigit($0) || $0 == "#" })
        else { return nil }
        if first == "#" {
            let digits = body.dropFirst()
            let hex = digits.first == "x" || digits.first == "X"
            let number = String(String.UnicodeScalarView(hex ? digits.dropFirst() : digits))
            guard !number.isEmpty, number.count <= 8, let code = UInt32(number, radix: hex ? 16 : 10),
                isValidReferenceCode(code), let scalar = Unicode.Scalar(code)
            else { return nil }
            return (String(Character(scalar)), close + 1)
        }
        return HTMLEntities.decode(String(String.UnicodeScalarView(body))).map { ($0, close + 1) }
    }

    /// The codes a numeric reference may name: no surrogates, no noncharacters, no control characters other than
    /// tab, line feed, form feed and carriage return.
    private static func isValidReferenceCode(_ code: UInt32) -> Bool {
        if (0xD800...0xDFFF).contains(code) || (0xFDD0...0xFDEF).contains(code) { return false }
        if code & 0xFFFF == 0xFFFF || code & 0xFFFF == 0xFFFE { return false }
        if code <= 0x08 || code == 0x0B || (0x0E...0x1F).contains(code) || (0x7F...0x9F).contains(code) { return false }
        return code <= 0x10FFFF
    }

    /// `https://…`, `mailto:…`, `//host`: a scheme of two or more characters (one letter is a drive).
    static func isExternal(_ destination: String) -> Bool {
        if destination.hasPrefix("//") { return true }
        var length = 0
        for scalar in destination.unicodeScalars {
            if scalar == ":" { return length >= 2 }
            let allowed =
                isASCIILetter(scalar) || (length > 0 && (isASCIIDigit(scalar) || "+-.".unicodeScalars.contains(scalar)))
            guard allowed else { return false }
            length += 1
        }
        return false
    }

    /// The path and the fragment of a destination of a Markdown link: `Note%20A.md#Head` gives `Note A.md` and
    /// `Head`. Invalid percent encoding is kept as written.
    static func split(destination: String) -> (path: String, fragment: String?) {
        func decode(_ text: String) -> String { text.removingPercentEncoding ?? text }
        guard let hash = destination.firstIndex(of: "#") else { return (decode(destination), nil) }
        return (decode(String(destination[..<hash])), decode(String(destination[destination.index(after: hash)...])))
    }
}
