import Foundation
import MarkdownKit
import VaultKit

/// Writing the path of a link again after the file it points to (or the note it is in) moved. The style of the
/// link stays: a name stays a name (longer only when it has to be to find the same file), a relative path stays
/// relative, a Markdown link stays a Markdown link with its percent encoding.
enum LinkRendering {
    /// One way to write the path part of a link: `source` goes into the text, `logical` is what a reader of the
    /// text understands by it (decoded), which is what resolving looks at.
    struct Spelling {
        var source: String
        var logical: String
        /// The destination of a Markdown link is written between `<` and `>`.
        var angled = false
    }

    /// A link in the text of a note, with the span of its path.
    struct Site {
        var link: Link
        var parsed: ParsedLink
        var units: [UInt16]
        var pathRange: Range<Int>
    }

    /// The span of the path in the text of a link: the target without `#fragment` and without the spaces around.
    /// Nil when the link has no target range.
    static func pathRange(of link: Link, in units: [UInt16]) -> Range<Int>? {
        guard let range = link.targetRange, range.upperBound <= units.count else { return nil }
        var start = range.lowerBound
        // The destination of a Markdown link is exact (`<␣Old.md>` is a name that starts with a space), and its `#`
        // is found as the renderer finds it (`a&#38;b.md#Heading` has the path `a&#38;b.md`).
        guard link.kind == .wikilink || link.kind == .embed else {
            let source = String(decoding: units[range], as: UTF16.self)
            return start..<(start + MarkdownDestination.pathLength(in: source))
        }
        var end = range.lowerBound
        while end < range.upperBound, units[end] != 0x23 { end += 1 }  // `#`
        while start < end, isSpace(units[start]) { start += 1 }
        while end > start, isSpace(units[end - 1]) { end -= 1 }
        return start..<end
    }

    private static func isSpace(_ unit: UInt16) -> Bool { unit == 0x20 || unit == 0x09 }

    /// The spellings that can point to `target` (a vault path) from the note at `from`, the most wanted first.
    static func spellings(at site: Site, target: String, from: String) -> [Spelling] {
        let (link, parsed, units, pathRange) = (site.link, site.parsed, site.units, site.pathRange)
        let targetParts = VaultPath.components(target)
        let fromParts = VaultPath.components(VaultPath.parent(of: from))
        let written = String(decoding: units[pathRange], as: UTF16.self)
        switch link.kind {
        case .markdown, .image:
            let absolute = link.target.hasPrefix("/")
            var parts = absolute ? targetParts : relative(from: fromParts, to: targetParts)
            if !absolute, parts.first != "..", link.target.hasPrefix("./") || parts.first?.contains(":") == true {
                // `./` keeps a first segment like `Release:2026.md` from being read as the scheme of a URL.
                parts.insert(".", at: 0)
            }
            let logical = (absolute ? "/" : "") + parts.joined(separator: "/")
            let openedAngle = pathRange.lowerBound > 0 && units[pathRange.lowerBound - 1] == 0x3C  // `<`
            return [
                Spelling(
                    source: encode(logical, written: written, inAngleBrackets: openedAngle), logical: logical,
                    angled: openedAngle)
            ]
        case .wikilink, .embed:
            let keepsExtension = !parsed.pointsToNote || link.target.lowercased().hasSuffix(".md")
            func leafSpelled(_ parts: [String]) -> [String] {
                guard !keepsExtension, let last = parts.last else { return parts }
                // `Release.beta` without `.md` would look like a file with an extension: the `.md` stays.
                let stripped = Keys.stripNoteExtension(last)
                let probe = MarkdownDocument("[[" + stripped + "]]").links.first
                return Array(parts.dropLast()) + [probe?.targetKind == .note ? stripped : last]
            }
            let candidates: [String]
            if LinkTarget.isRelative(parsed) {
                var parts = relative(from: fromParts, to: targetParts)
                // Without a dot the path would be read from the root of the vault.
                if parts.first != ".." && parts.first != "." { parts.insert(".", at: 0) }
                candidates = [leafSpelled(parts).joined(separator: "/")]
            } else {
                // Never shorter than what was written; longer while the shorter form finds another file.
                let writtenDepth = VaultPath.components(link.target).count
                let first = max(1, min(writtenDepth, targetParts.count))
                var named = (first...max(first, targetParts.count)).map {
                    leafSpelled(Array(targetParts.suffix($0))).joined(separator: "/")
                }
                // The last resort: a path from the note, which finds the file whatever else has the name.
                var parts = relative(from: fromParts, to: targetParts)
                if parts.first != ".." { parts.insert(".", at: 0) }
                named.append(leafSpelled(parts).joined(separator: "/"))
                candidates = named
            }
            return candidates.filter(isWritableInWikilink).map { Spelling(source: $0, logical: $0) }
        }
    }

    /// The link the new spelling makes, read by MarkdownKit as it will be when the note is read again.
    static func reparsed(_ spelling: Spelling, like link: Link) -> ParsedLink? {
        let text: String
        let destination =
            spelling.angled || spelling.source.contains(" ") ? "<" + spelling.source + ">" : spelling.source
        switch link.kind {
        case .wikilink: text = "[[" + spelling.source + "]]"
        case .embed: text = "![[" + spelling.source + "]]"
        case .markdown: text = "[x](" + destination + ")"
        case .image: text = "![x](" + destination + ")"
        }
        let links = MarkdownDocument(text).links
        guard links.count == 1, let parsed = links.first.flatMap(ParsedLink.init(_:)) else { return nil }
        return parsed
    }

    /// `|`, `#`, `[` and `]` end or break a wikilink; a name with them cannot be written in one.
    private static func isWritableInWikilink(_ path: String) -> Bool {
        // `%%` would start or end a comment, a backtick may pair with another one into a code span.
        !path.isEmpty && !path.contains("%%") && !path.contains("`")
            && !path.unicodeScalars.contains { "|#[]\n\r".unicodeScalars.contains($0) }
    }

    /// The path from a folder to a file: `..` for each step up, then down.
    static func relative(from folder: [String], to target: [String]) -> [String] {
        func key(_ part: String) -> String { VaultPath.normalized(part) }
        var common = 0
        while common < min(folder.count, target.count - 1), key(folder[common]) == key(target[common]) { common += 1 }
        return Array(repeating: "..", count: folder.count - common) + target[common...]
    }

    /// Percent encoding of the destination of a Markdown link. Only what has to be encoded is, plus the letters
    /// outside ASCII when the destination was written that way.
    private static func encode(_ path: String, written: String, inAngleBrackets: Bool) -> String {
        let encodesNonASCII = hasEncodedNonASCII(written)
        // `%`, `#`, `|`, `<`, `>`, `\`, `&` (an HTML entity), a backtick and line breaks.
        let alwaysEncoded: Set<UInt32> = [0x25, 0x23, 0x7C, 0x3C, 0x3E, 0x5C, 0x26, 0x60, 0x0A, 0x0D]
        let encodedOutsideBrackets: Set<UInt32> = [0x20, 0x28, 0x29, 0x5B, 0x5D, 0x22, 0x3F, 0x09]
        var result = ""
        for scalar in path.unicodeScalars {
            let value = scalar.value
            let encode =
                alwaysEncoded.contains(value) || (!inAngleBrackets && encodedOutsideBrackets.contains(value))
                || value < 0x20 || (encodesNonASCII && value > 0x7E)
            if encode {
                for byte in String(scalar).utf8 { result += "%" + hex(byte) }
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    private static func hasEncodedNonASCII(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        for index in scalars.indices where scalars[index] == "%" && index + 2 < scalars.count {
            if let value = UInt8(String(scalars[index + 1]) + String(scalars[index + 2]), radix: 16), value >= 0x80 {
                return true
            }
        }
        return false
    }

    private static func hex(_ byte: UInt8) -> String {
        let digits = Array("0123456789ABCDEF")
        return String([digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]])
    }
}
