import Foundation

/// Where the note of a shared item goes.
public enum ShareClipPlace: Codable, Equatable, Hashable, Sendable {
    case inbox
    case webClips
    /// A folder of the vault the list of places was made of (``SharePlaces``).
    case folder(String)

    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        switch value {
        case "inbox": self = .inbox
        case "webclips": self = .webClips
        default:
            guard value.hasPrefix("folder:") else {
                throw DecodingError.dataCorrupted(
                    .init(codingPath: decoder.codingPath, debugDescription: "Unknown place."))
            }
            self = .folder(String(value.dropFirst("folder:".count)))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .inbox: try container.encode("inbox")
        case .webClips: try container.encode("webclips")
        case .folder(let path): try container.encode("folder:" + path)
        }
    }
}

/// Something handed over by a Share extension (docs/10, "Sdílení do Note62"): the one record that the extension (a
/// sandboxed process of its own) writes into the shared mailbox and the app reads. It only holds what the sharing app
/// sent and the user typed; the note is made from it by ``WebClipNote``. Records of older builds hold a link only, so
/// everything added since is optional.
public struct ShareClip: Codable, Equatable, Sendable {
    /// The shared address; empty when a text was shared.
    public var url: String
    /// The title of the page (the user may have edited it); empty when there is none.
    public var title: String
    /// The tags the user typed (may be empty).
    public var tags: [String]
    /// The text selected in the sharing app, `nil` when it sent none.
    public var selection: String?
    /// The shared text, when there is no address.
    public var text: String?
    /// The article of the page as Markdown, when the whole article is saved (#1560). Its pictures have their web
    /// addresses; the app downloads them when it takes the record.
    public var article: String?
    /// What the user wrote about it.
    public var comment: String?
    /// The chosen place; `nil`: WebClips for an address, the Inbox for anything else.
    public var place: ShareClipPlace?
    /// The vault a chosen folder is of.
    public var vault: UUID?
    /// The files that lie beside the record.
    public var files: [ShareClipFile]?
    /// When it was shared.
    public var captured: Date

    public init(
        url: String = "", title: String = "", tags: [String] = [], selection: String? = nil, text: String? = nil,
        article: String? = nil, comment: String? = nil, place: ShareClipPlace? = nil, vault: UUID? = nil,
        files: [ShareClipFile]? = nil, captured: Date
    ) {
        self.url = url
        self.title = title
        self.tags = tags
        self.selection = selection
        self.text = text
        self.article = article
        self.comment = comment
        self.place = place
        self.vault = vault
        self.files = files
        self.captured = captured
    }

    /// What the note of a record is made of.
    public enum Content: Equatable, Sendable {
        /// A web clip; the contact cards that came with the address are its ``files``.
        case link(URL)
        case text(String)
        case files([ShareClipFile])
    }

    /// `nil` when the record holds neither files, nor a web address, nor a text.
    public var content: Content? {
        let address = WebClipNote.address(of: self)
        // A card beside an address belongs to it: the address is what was shared.
        if let files, !files.isEmpty, address == nil || !files.allSatisfy(\.isCard) { return .files(files) }
        if let address { return .link(address) }
        guard url.isEmpty, let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return .text(text)
    }

    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// The text of the note a ``ShareClip`` becomes, and its file name (the rules of #722). Pure: no vault is touched.
public enum WebClipNote {
    /// The folder inside the folder with the role Resources that takes the notes.
    public static let folderName = "WebClips"
    /// The folder used when the vault has no folder with the role Resources.
    public static let fallbackResourcesFolder = "Resources"
    /// The longest file name (without extension) taken from a title.
    public static let nameLimit = 80

    /// The vault path of the target folder: `WebClips` in `resources` (the folder with the role Resources, `nil`:
    /// none, so `Resources/`).
    public static func folder(resources: String?) -> String {
        VaultPath.join(resources ?? fallbackResourcesFolder, folderName)
    }

    /// The parsed address of `clip`: an `http` or `https` link with a host, else `nil` (not a link to keep).
    public static func address(of clip: ShareClip) -> URL? {
        let text = clip.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
            let host = url.host(), !host.isEmpty
        else { return nil }
        return url
    }

    /// The file name (without extension) for a note called `title` about `url`: characters a name cannot hold are
    /// replaced by a space (a leading dot dropped), whitespace is collapsed, the name is cut to ``nameLimit``
    /// characters at the end of a word, and an empty title gives the domain of the address.
    public static func fileName(title: String, url: URL?) -> String {
        let name = shorten(clean(title))
        if !name.isEmpty { return name }
        let domain = shorten(clean(url.map(siteName) ?? ""))
        return domain.isEmpty ? "Web clip" : domain
    }

    /// The text of the note: the frontmatter (`source_url`, `captured`, `type: source`, `tags`), the link, the
    /// comment, the selection as a quote and the article. With an article the title is a heading above the link, whose
    /// text is then the name of the site (#1586).
    /// `id` (the identity of the record in the mailbox) is written as `share_id`, so an interrupted import is
    /// recognized by the note it already made. `files`: the links to the contact cards that came with the address.
    public static func text(for clip: ShareClip, url: URL, id: String? = nil, files: [String] = []) -> String {
        var lines = frontmatter(
            for: clip, id: id, source: ["source_url: \(quoted(url.absoluteString))"], type: ["type: source"])
        let article = paragraph(clip.article)
        if article == nil {
            lines.append(link(title: displayTitle(clip, url: url), url: url))
        } else {
            let site = siteName(of: url)
            let title = plainText(clip.title)
            lines += ["# " + (title.isEmpty ? plainText(site) : title), "", link(title: site, url: url)]
        }
        if let comment = paragraph(clip.comment) {
            lines.append("")
            lines.append(comment)
        }
        // Older records have the text that came with an address and a card in `text`.
        for part in [clip.selection, clip.text == clip.selection ? nil : clip.text] {
            guard let quote = quote(part) else { continue }
            lines.append("")
            lines.append(quote)
        }
        if let article { lines += ["", article] }
        if !files.isEmpty {
            lines.append("")
            lines += files
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// The text of the note of a shared text: the frontmatter (`captured`, `tags`), the comment and the text.
    public static func note(for clip: ShareClip, text: String, id: String? = nil) -> String {
        var lines = frontmatter(for: clip, id: id)
        if let comment = paragraph(clip.comment) { lines += [comment, ""] }
        lines.append(paragraph(text) ?? "")
        return lines.joined(separator: "\n") + "\n"
    }

    /// The file name (without extension) of the note of a shared text: its title, else its first line.
    public static func fileName(title: String, text: String) -> String {
        let name = shorten(clean(title))
        if !name.isEmpty { return name }
        let marks = CharacterSet(charactersIn: "#-*+> ").union(.whitespaces)
        for line in text.split(whereSeparator: \.isNewline) {
            let first = shorten(clean(String(line).trimmingCharacters(in: marks)))
            if !first.isEmpty { return first }
        }
        return "Shared text"
    }

    /// The frontmatter line that holds the identity of the record (what ``text(for:url:id:)`` writes).
    public static func shareIDLine(_ id: String) -> String { "share_id: \(quoted(id))" }

    /// The tags without `#`, whitespace turned into `-`, empty ones and repeats (by case) dropped.
    static func normalizedTags(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in tags {
            let words = raw.split(whereSeparator: \.isWhitespace).joined(separator: "-")
            let tag = String(words.drop(while: { $0 == "#" }))
            guard !tag.isEmpty, seen.insert(tag.lowercased()).inserted else { continue }
            result.append(tag)
        }
        return result
    }

    /// The selection as a Markdown quote (every line behind `> `); `nil` when it is blank.
    static func quote(_ selection: String?) -> String? {
        guard let selection, !selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let lines = selection.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        return lines.map { $0.allSatisfy(\.isWhitespace) ? ">" : "> \($0)" }.joined(separator: "\n")
    }

    // MARK: -

    /// The lines of the frontmatter and the empty line after it.
    private static func frontmatter(
        for clip: ShareClip, id: String?, source: [String] = [], type: [String] = []
    ) -> [String] {
        // The identity goes first: a note is searched by it in its first bytes, and a long address must not push it out.
        var lines = ["---"]
        if let id { lines.append(shareIDLine(id)) }
        lines += source
        lines.append("captured: \(timestamp(clip.captured))")
        lines += type
        let tags = normalizedTags(clip.tags)
        if !tags.isEmpty { lines.append("tags: [\(tags.map(quoted).joined(separator: ", "))]") }
        lines += ["---", ""]
        return lines
    }

    /// `text` with one kind of line break and without blank ends; `nil` when nothing is left.
    private static func paragraph(_ text: String?) -> String? {
        let result = (text ?? "").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(
            of: "\r", with: "\n"
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }

    /// The host of `url` without `www.`.
    private static func siteName(of url: URL) -> String {
        let host = url.host() ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// `text` of a page on one line of Markdown, in which nothing but text is made of it: no link, also of a bare
    /// address, no embed, tag, HTML, code, math, comment or formatting. A mark that means nothing where it is stays
    /// without a backslash.
    static func plainText(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let marks = Array(line.unicodeScalars.filter { $0.properties.generalCategory != .control })
        var result = String.UnicodeScalarView()
        for (index, mark) in marks.enumerated() {
            let before = index > 0 ? marks[index - 1] : " "
            let after = index + 1 < marks.count ? marks[index + 1] : " "
            let isMark =
                switch mark {
                case "\\", "`", "*", "_", "[", "]", "<", "$", "^", "|", "~", "{", "#": true
                case "%", "=": before == mark || after == mark
                case "&", "@": after != " "
                case ":": after != " " && !("0"..."9").contains(after)
                case ".": String(String.UnicodeScalarView(marks[..<index].suffix(3))).lowercased() == "www"
                default: false
                }
            if isMark { result.append("\\") }
            result.append(mark)
        }
        return String(result)
    }

    private static func displayTitle(_ clip: ShareClip, url: URL) -> String {
        let title = clip.title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return title.isEmpty ? url.absoluteString : title
    }

    /// `[title](url)`: brackets in the title are escaped, spaces and parentheses in the address are encoded.
    private static func link(title: String, url: URL) -> String {
        let text = title.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        let target = url.absoluteString.replacingOccurrences(of: " ", with: "%20")
            .replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
        return "[\(text)](\(target))"
    }

    private static func clean(_ text: String) -> String {
        let forbidden = CharacterSet(charactersIn: "[]#^|\\/:*?\"<>").union(.controlCharacters).union(.newlines)
        let replaced = String(String.UnicodeScalarView(text.unicodeScalars.map { forbidden.contains($0) ? " " : $0 }))
        var name = replaced.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while name.hasPrefix(".") { name.removeFirst() }
        return name.trimmingCharacters(in: .whitespaces)
    }

    private static func shorten(_ name: String) -> String {
        var result = name
        if name.count > nameLimit {
            let cut = name.prefix(nameLimit)
            let atWordEnd = name[name.index(name.startIndex, offsetBy: nameLimit)].isWhitespace
            if !atWordEnd, let space = cut.lastIndex(where: \.isWhitespace) {
                result = String(cut[..<space])
            } else {
                result = String(cut)
            }
        }
        while let last = result.last, last == "." || last.isWhitespace { result.removeLast() }
        return result
    }

    /// A YAML double-quoted string.
    private static func quoted(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    out += String(format: "\\u%04X", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }

    /// The time in UTC, as a YAML timestamp (`2026-12-18T09:30:00Z`).
    private static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }
}
