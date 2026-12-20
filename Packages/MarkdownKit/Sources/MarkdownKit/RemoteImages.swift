import Foundation

/// An image of a note that is loaded from the internet: `![](https://…)` or `<img src="https://…">`.
public struct RemoteImageReference: Sendable, Equatable {
    /// The address (`https`), with the character references of an HTML attribute (`&amp;`) resolved.
    public let url: String
    /// UTF-16 range of the address as it is written in the text: what is replaced when the image becomes a file.
    public let range: Range<Int>
    /// Written as an HTML `<img src>`: the preview does not resolve the vault files of those, only of Markdown images.
    public let isHTML: Bool
}

/// Finds the remote images of a note, the ones the preview would show (docs/04), and rewrites their addresses.
public enum RemoteImages {
    /// A cheap test before any parsing: a note that has no `http` in it has no remote image.
    public static func mayContain(_ text: String) -> Bool {
        text.range(of: "http", options: .caseInsensitive) != nil
    }

    /// The remote images of `text` in the order they are written: Markdown images (also through a reference
    /// definition) and `<img src>` in HTML. Code (fenced, indented, inline), comments and math are not searched.
    public static func find(in text: String) -> [RemoteImageReference] {
        guard mayContain(text) else { return [] }
        let document = MarkdownDocument(text)
        var found: [RemoteImageReference] = []
        let dead = document.tokens.filter { deadKinds.contains($0.kind) }.map(\.range)
        func isDead(_ offset: Int) -> Bool { dead.contains { $0.contains(offset) } }
        // A definition that images and links share (`![a][p]`, `[b][p]`) is a `.markdown` link used by an image.
        for link in document.links where (link.kind == .image || link.isUsedByImage) && link.isExternal {
            guard let range = link.targetRange else { continue }
            // The destination as the preview reads it: character references and escapes resolved.
            let url = link.target.trimmingCharacters(in: .whitespaces)
            if isSecure(url) { found.append(RemoteImageReference(url: url, range: range, isHTML: false)) }
        }
        // An image whose destination lies on another line than its `](` is not in `links` (the model reads line by line).
        let known = Set(document.links.compactMap(\.targetRange))
        for item in document.inlineDestinations(includingExternal: true)
        where item.isImage && item.spansLines && !known.contains(item.range) {
            guard let opener = item.labelStart, !isDead(opener), !isDead(item.range.lowerBound) else { continue }
            let url = unescaped(document.substring(item.range).trimmingCharacters(in: .whitespacesAndNewlines))
            if isSecure(url) { found.append(RemoteImageReference(url: url, range: item.range, isHTML: false)) }
        }
        let nsText = text as NSString
        let matches = htmlImage.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        for match in matches {
            guard
                let group = (1...3).map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound }),
                !isDead(match.range.location)
            else { continue }
            let raw = nsText.substring(with: group)
            let url = raw.replacingOccurrences(of: "&amp;", with: "&")
            if isSecure(url) {
                found.append(
                    RemoteImageReference(
                        url: url, range: group.location..<(group.location + group.length), isHTML: true))
            }
        }
        return found.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// `text` with each range replaced by its text. The rest stays byte for byte. Ranges must not overlap.
    public static func rewriting(_ text: String, _ replacements: [(range: Range<Int>, with: String)]) -> String {
        let source = text as NSString
        var result = ""
        var position = 0
        for item in replacements.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            guard item.range.lowerBound >= position, item.range.upperBound <= source.length else { continue }
            result += source.substring(with: NSRange(location: position, length: item.range.lowerBound - position))
            result += item.with
            position = item.range.upperBound
        }
        return result + source.substring(from: position)
    }

    /// Only `https`: the `img-src` of the preview allows nothing else even after "Show", so an `http` image would
    /// stay blocked. It is not offered rather than reported as shown (#967).
    private static func isSecure(_ url: String) -> Bool { url.lowercased().hasPrefix("https://") }

    /// A destination written across lines the way the renderer reads it: backslash escapes of punctuation and
    /// character references (`&amp;`) resolved.
    private static func unescaped(_ raw: String) -> String {
        var result = ""
        var escaping = false
        for character in raw {
            if escaping, character.isASCII, character.isPunctuation || character.isSymbol {
                result.append(character)
            } else if escaping {
                result.append("\\")
                result.append(character)
            } else if character != "\\" {
                result.append(character)
            }
            escaping = !escaping && character == "\\"
        }
        return result.replacingOccurrences(of: "&amp;", with: "&")
    }

    private static let deadKinds: Set<TokenKind> = [
        .frontmatter, .codeBlock, .indentedCode, .inlineCode, .comment, .mathBlock, .math,
    ]

    // The value of `src` in an `<img>` tag: in double quotes, in single quotes, or bare.
    // swiftlint:disable:next force_try
    private static let htmlImage = try! NSRegularExpression(
        pattern: #"<img\b[^>]*?\bsrc\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#, options: [.caseInsensitive])
}
