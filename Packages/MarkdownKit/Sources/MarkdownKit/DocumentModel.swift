import Foundation

/// Where an element is in the note. Offsets count UTF-16 code units from the start of the text (a BOM counts),
/// lines are 0-based and end at `\n`, `\r\n` or `\r`.
public struct SourceSpan: Sendable, Hashable {
    /// The range in UTF-16 code units. It does not include the line terminator unless the element is made of
    /// whole lines that the model says include it.
    public var range: Range<Int>
    /// The first and the last line the range touches.
    public var lines: ClosedRange<Int>
    /// UTF-16 offset of `range.lowerBound` from the start of its line.
    public var column: Int

    /// The first line.
    public var line: Int { lines.lowerBound }

    public var nsRange: NSRange { NSRange(location: range.lowerBound, length: range.count) }
}

/// An ATX heading `## Text`.
public struct Heading: Sendable, Hashable {
    /// 1...6.
    public var level: Int
    /// The text as written (inline markup stays), without the closing `#`s and the spaces around.
    /// Not normalized: compare with `Link.heading` after NFC and ignoring case, as links are resolved (docs/02).
    public var text: String
    /// The whole line without its terminator (including `>` and list markers in front of it).
    public var location: SourceSpan
    /// UTF-16 range of `text`.
    public var textRange: Range<Int>
}

/// A tag `#tag` or `#area/sub` in the text (not in the frontmatter, see `Frontmatter.tags`).
public struct Tag: Sendable, Hashable {
    /// Without `#`, in NFC, as written.
    public var name: String
    /// Location including the `#`.
    public var location: SourceSpan

    /// `#Zahrada` and `#zahrada` are the same tag (docs/02): the name in NFC, lower case.
    public var key: String { name.lowercased() }

    /// `area/sub` gives `["area", "sub"]`.
    public var components: [String] { name.split(separator: "/", omittingEmptySubsequences: false).map(String.init) }
}

/// A block ID `^id` at the end of a paragraph or list item.
public struct BlockID: Sendable, Hashable {
    /// Without `^`.
    public var id: String
    /// Location including the `^`.
    public var location: SourceSpan
    /// The lines of the block the ID belongs to: from the first line of its paragraph or list item to the line
    /// of the ID. (Quotes and tables are not told apart further than the tokenizer does; a lazy continuation line is part of the paragraph.)
    public var blockLines: ClosedRange<Int>
}

/// A `%% comment %%`, possibly over several lines.
public struct HiddenComment: Sendable, Hashable {
    /// From the opening to the closing `%%` (on different lines, container markers between are inside).
    public var location: SourceSpan
    /// The text between the markers, with `\n` for line terminators.
    public var text: String
}

/// A fenced code block. `tasks`, `view`, `mermaid`, `plantuml`, `graphviz` (`dot` or `graphviz`) and `markmap` have meaning for Note62.
public struct CodeBlock: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case tasks
        case view
        case mermaid
        case plantuml
        /// Info string `dot` or `graphviz`.
        case graphviz
        case markmap
        /// Any other language (or none).
        case other

        /// The preview draws a block of this kind as a diagram (the one list of them: panels read it, not copy it).
        public var isDiagram: Bool {
            switch self {
            case .mermaid, .plantuml, .graphviz, .markmap: true
            case .tasks, .view, .other: false
            }
        }
    }

    public var kind: Kind
    /// The first word of the info string as written (`Mermaid`), nil without an info string.
    public var language: String?
    /// The whole info string, trimmed (`tasks {x}` gives `tasks {x}`).
    public var info: String
    /// From the opening fence to the end of the closing fence, or to the end of the last line when the block is
    /// not closed (it ends with its container or the note).
    public var location: SourceSpan
    /// The lines between the fences, joined with `\n`, without the markers of enclosing quotes and list items.
    public var content: String
    /// Whole lines of the content from the start of the first to the end of the last (without terminator), nil
    /// when the block is empty.
    public var contentRange: Range<Int>?
    public var isClosed: Bool
}

/// A display math block `$$ ... $$` (over lines, or `$$x$$` on one line).
public struct MathBlock: Sendable, Hashable {
    /// From the first `$$` line to the end of the last line (without terminator): the block ends with the line that
    /// has a `$$`, or with its container or the note when it is not closed (as in the preview).
    public var location: SourceSpan
    /// The lines of the block, joined with `\n`, without the markers of enclosing quotes and list items.
    public var content: String
    public var isClosed: Bool
}

/// A callout, a blockquote starting with `[!name]`, optionally `[!name]{.red.home}` (docs/02).
public struct Callout: Sendable, Hashable {
    public enum Fold: Sendable, Hashable {
        case notFoldable
        /// `[!tip]-`: collapsed by default.
        case collapsed
        /// `[!tip]+`: expanded by default.
        case expanded
    }

    /// The name as written, without `!`, the attributes and the fold sign (trimmed): `Warning`, `Trhni si`.
    public var type: String
    /// One of `note`, `info`, `tip`, `success`, `question`, `warning`, `danger`, `bug`, `example`, `quote`, `you`,
    /// `agent`: aliases are mapped and any other name (a callout with its own name) is `note` (docs/02).
    public var canonicalType: String
    /// The name is a built-in type or an alias (in any case); `false` for a callout with its own name.
    public var isKnownType: Bool
    /// The color: the one the attributes name, otherwise the default of the type (`note`'s for its own name). One of
    /// `CalloutVocabulary.colors`.
    public var color: String
    /// The icon (a name from `CalloutVocabulary.icons`): the default one of a built-in type without attributes, the
    /// one named in the attributes, otherwise `nil` (`{}`, `{.blue}`, an own name without attributes).
    public var icon: String?
    /// There are attributes `{…}` behind the name, even an empty one.
    public var hasAttributes: Bool
    public var fold: Fold
    /// The rest of the first line after the marker, trimmed; empty when there is none.
    public var title: String
    /// From the `>` of the first line to the end of the last line (without terminator).
    public var location: SourceSpan

    static let canonicalTypes: Set<String> = [
        "note", "info", "tip", "success", "question", "warning", "danger", "bug", "example", "quote", "you", "agent",
    ]
    static let aliases: [String: String] = [
        "abstract": "info", "summary": "info", "tldr": "info", "todo": "info", "hint": "tip", "check": "success",
        "done": "success", "help": "question", "faq": "question", "caution": "warning", "attention": "warning",
        "error": "danger", "fail": "danger", "failure": "danger", "missing": "danger", "cite": "quote",
    ]

    /// The color and the icon named by the classes of `{.red.home}`: a word that is no color and no icon is ignored,
    /// the first color and the first icon win.
    public struct Attributes {
        public var color: String?
        public var icon: String?

        public init(_ text: String) {
            for word in text.split(whereSeparator: { $0 == " " || $0 == "\t" }) where word.hasPrefix(".") {
                for name in word.split(separator: ".").map(String.init) {
                    if color == nil, CalloutVocabulary.colorSet.contains(name) {
                        color = name
                    } else if icon == nil, CalloutVocabulary.iconSet.contains(name) {
                        icon = name
                    }
                }
            }
        }
    }

    /// The color and the icon of a callout (docs/02): the attributes give the color, otherwise the default of the
    /// type; with attributes the icon is only the one they name, without them a built-in type has its default icon.
    public static func style(canonical: String, isKnown: Bool, attributes: Attributes?) -> (
        color: String, icon: String?
    ) {
        let fallback = CalloutVocabulary.defaults[canonical] ?? ("blue", "pencil")
        let color = attributes?.color ?? fallback.color
        if let attributes { return (color, attributes.icon) }
        return (color, isKnown ? fallback.icon : nil)
    }

    /// The canonical type for a type as written, and whether it was known.
    public static func resolve(_ type: String) -> (canonical: String, isKnown: Bool) {
        let key = type.lowercased()
        if canonicalTypes.contains(key) { return (key, true) }
        if let canonical = aliases[key] { return (canonical, true) }
        return ("note", false)
    }
}

/// A line of a task `- [ ] text`. What a task means (dates, priority, subtasks) is `TasksKit`'s business.
public struct TaskLine: Sendable, Hashable {
    public var state: TaskMarkerState
    /// The line without its terminator (with the markers of quotes and the indentation).
    public var location: SourceSpan
    /// UTF-16 range of the checkbox `[ ]`.
    public var checkboxRange: Range<Int>
}

/// A link, an embed or an image.
///
/// A reference link `[text][label]` has no destination: the link of the model is the definition
/// `[label]: destination "title"` (one for each label, the first one in the note), a `.markdown` link, or an
/// `.image` when only images use the label. Its `location` is the definition from `[` to the end of the
/// destination or the title, `text` is the label, `targetRange` the destination, so what a rename rewrites is in
/// the span of the link. The uses of the label are not links of the model.
public struct Link: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        /// `[[Note]]`
        case wikilink
        /// `![[file.png]]`
        case embed
        /// `[text](path.md)`
        case markdown
        /// `![alt](path.png)`
        case image
    }

    public var kind: Kind
    /// The whole link, including `!` and the brackets.
    public var location: SourceSpan
    /// Wikilink and embed: the note or file name or path, trimmed (`.md` stays; use `noteReference`); empty for
    /// `[[#Heading]]`. Markdown link and image: the path of the destination without `#fragment`, percent-decoded
    /// and unescaped; for an external URL the whole URL.
    public var target: String
    /// `#Heading` of the link (also `[x](Note.md#Heading)`), trimmed, nil when there is none.
    public var heading: String?
    /// `#^id` of the link, without `^`.
    public var blockID: String?
    /// `#page=3` of a link to a PDF (only when the target is a `.pdf`; for a note it is a heading).
    public var page: Int?
    /// The text after `|` of a wikilink or embed (without the size), the label of a Markdown link, the alt text of
    /// an image. Nil when there is none or it is empty.
    public var text: String?
    /// The title of a Markdown link or image: `[a](b "title")`.
    public var title: String?
    /// Width and height in px of an embed of an image or a PDF: `![[a.png|300]]`, `![[a.png|300x200]]`. For other
    /// targets (a note) the number is the text.
    public var width: Int?
    public var height: Int?
    /// `https://…`, `mailto:…`, `//host/…`: not a note or a file of the vault.
    public var isExternal: Bool
    /// UTF-16 range of the target as written (before `|`, with `#fragment`; for Markdown links the destination
    /// without `<>`), nil when it is empty. This is what a rename rewrites.
    public var targetRange: Range<Int>?
    /// UTF-16 range of `text` as written.
    public var textRange: Range<Int>?
    /// A link of the model that is the definition of a reference label (`[pic]: path`) which an image uses (`![a][pic]`),
    /// whatever else uses it: `kind` is `.image` only when images use it alone.
    public var isUsedByImage = false

    /// `![[…]]` and `![…](…)`.
    public var isEmbed: Bool { kind == .embed || kind == .image }

    /// `target` the way notes are compared (docs/02): without a `.md` extension, in NFC.
    public var noteReference: String {
        var name = target
        if name.count > 3, name.lowercased().hasSuffix(".md") { name.removeLast(3) }
        return name.precomposedStringWithCanonicalMapping
    }

    /// What an embed shows (by the extension of the target).
    public enum EmbedKind: Sendable, Hashable {
        case note
        case image
        case pdf
        case audio
        case video
        /// A diagram source: `.mermaid`, `.mmd`, `.puml`, `.plantuml` (drawn as a diagram, docs/05).
        case diagram
        case other
    }

    /// The extensions of the diagram sources. The same as `VaultKit.DiagramFile.allExtensions` (a test of
    /// `IndexKit` checks it; `MarkdownKit` does not depend on `VaultKit`).
    static let diagramExtensions: Set<String> = ["mermaid", "mmd", "puml", "plantuml"]

    /// The extension when it is one (up to six letters and digits, at least one letter), else empty.
    private static func plausibleExtension(_ ext: String) -> String {
        let scalars = ext.unicodeScalars
        let valid = ext.count <= 6 && scalars.allSatisfy { isASCIILetter($0) || isASCIIDigit($0) }
        return valid && scalars.contains(where: isASCIILetter) ? ext : ""
    }

    /// The kind of file the target is.
    public var targetKind: EmbedKind { Self.kind(ofTarget: target) }

    /// The kind of file a target name or path points to (by its extension).
    public static func kind(ofTarget target: String) -> EmbedKind {
        // A dot in a note name (`Verze 1.2`) is not an extension: it has to look like one.
        let fileName = target.split(separator: "/", omittingEmptySubsequences: false).last ?? ""
        let parts = fileName.split(separator: ".", omittingEmptySubsequences: false)
        let last = parts.count > 1 ? String(parts[parts.count - 1]).lowercased() : ""
        // `.mermaid` and `.plantuml` are longer than what `plausibleExtension` accepts, and a file name that ends
        // with one of them is a diagram (a name with a dot, `Verze 1.2`, is still a note).
        if diagramExtensions.contains(last), !(parts.dropLast().joined(separator: ".")).isEmpty { return .diagram }
        let ext = parts.count > 1 ? Self.plausibleExtension(last) : ""
        switch ext {
        case "", "md", "markdown": return .note
        case "png", "jpg", "jpeg", "gif", "webp", "svg", "heic", "heif", "avif", "bmp", "tiff", "tif": return .image
        case "pdf": return .pdf
        case "mp3", "m4a", "wav", "flac", "ogg", "aac", "aiff": return .audio
        case "mp4", "mov", "m4v", "webm", "mkv": return .video
        default: return .other
        }
    }
}
