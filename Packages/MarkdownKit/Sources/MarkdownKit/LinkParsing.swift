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

    /// CommonMark backslash escapes: `\(` is `(`, a backslash before anything else stays.
    static func unescape(_ scalars: ArraySlice<Unicode.Scalar>) -> String {
        var result = String.UnicodeScalarView()
        var i = scalars.startIndex
        while i < scalars.endIndex {
            if scalars[i] == "\\", i + 1 < scalars.endIndex, isASCIIPunctuation(scalars[i + 1]) {
                result.append(scalars[i + 1])
                i += 2
            } else {
                result.append(scalars[i])
                i += 1
            }
        }
        return String(result)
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
