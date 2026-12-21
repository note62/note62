import Crypto
import Foundation
import MarkdownKit
import TasksKit
import VaultKit

/// Keys under which paths and names are compared (docs/02): NFC, and for names also case folded.
enum Keys {
    /// Path key: NFC (names are case sensitive on most volumes, so is the key).
    static func path(_ path: String) -> String { VaultPath.normalized(path) }

    /// The name of a file without `.md`.
    static func stripNoteExtension(_ name: String) -> String {
        // The same rule as `Link.noteReference` of MarkdownKit.
        guard name.count > 3, name.lowercased().hasSuffix(".md") else { return name }
        return String(name.dropLast(3))
    }

    /// Folded key of a path without the `.md` extension.
    static func fold(path: String) -> String { VaultPath.folded(stripNoteExtension(path)) }

    /// Folded key of the last component of a path or reference, without `.md`.
    static func name(of path: String) -> String {
        VaultPath.folded(stripNoteExtension(VaultPath.name(of: path)))
    }

    /// Folded key of a file name as is (attachments keep their extension).
    static func fileName(of path: String) -> String { VaultPath.folded(VaultPath.name(of: path)) }

    static func isNote(_ path: String) -> Bool { (path as NSString).pathExtension.lowercased() == "md" }

    /// Extensions of the data files whose text is searched (docs/17): the types of ``DataFile`` and XML and HTML.
    static let dataExtensions: Set<String> = DataFile.allExtensions.union(["xml", "html", "htm"])

    static func isDataFile(_ path: String) -> Bool {
        let name = VaultPath.name(of: path)
        return !(name as NSString).deletingPathExtension.isEmpty
            && dataExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    static func attachmentKind(_ path: String) -> String {
        if isDataFile(path) { return "data" }
        switch (path as NSString).pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "webp", "svg", "heic", "heif", "avif", "bmp", "tiff", "tif": return "image"
        case "pdf": return "pdf"
        case "mp3", "m4a", "wav", "flac", "ogg", "aac", "aiff": return "audio"
        case "mp4", "mov", "m4v", "webm", "mkv": return "video"
        default: return "other"
        }
    }
}

/// The hash the index stores for a note: SHA-256 of the text as `Vault.readNote` gives it (no BOM, line endings
/// as they are). The indexer and everything that compares with the stored hash (`LinkRefactor`) use this one
/// function, so that they cannot differ.
func noteContentHash(_ text: String) -> String {
    sha256Hex(Data(text.utf8))
}

func sha256Hex(_ data: Data) -> String {
    let digits = Array("0123456789abcdef".utf8)
    var output: [UInt8] = []
    output.reserveCapacity(64)
    for byte in SHA256.hash(data: data) {
        output.append(digits[Int(byte >> 4)])
        output.append(digits[Int(byte & 0x0F)])
    }
    return String(bytes: output, encoding: .utf8) ?? ""
}

/// What indexing needs to know about one task line.
struct ParsedTask: Sendable {
    var item: TaskItem
    var parentLine: Int?
    var subtaskCount: Int
    var completedSubtaskCount: Int
    /// The line means something else on its own than in the note: a `%%` comment that is closed on a later line.
    /// The stored line is then read with a closing line appended.
    var needsContext = false
}

struct ParsedLink: Sendable {
    var kind: IndexedLinkKind
    var target: String
    var heading: String?
    var blockID: String?
    var line: Int
    /// Wikilinks and embeds: points to a note rather than to a file.
    var pointsToNote: Bool
}

extension ParsedLink {
    /// The link as the index stores it. Nil for an external URL and for a link without a target (`[[]]`).
    init?(_ link: Link) {
        guard !link.isExternal else { return nil }
        // MarkdownKit has decoded and trimmed the target already (`%20A.md` is ` A.md`): keep it as it is.
        if link.target.isEmpty && link.heading == nil && link.blockID == nil { return nil }
        let kind: IndexedLinkKind
        switch link.kind {
        case .wikilink: kind = .wikilink
        case .embed: kind = .embed
        case .markdown: kind = .markdown
        case .image: kind = .image
        }
        self.init(
            kind: kind, target: link.target, heading: link.heading, blockID: link.blockID,
            line: link.location.line, pointsToNote: link.targetKind == .note)
    }
}

struct ParsedTag: Sendable {
    var key: String
    var name: String
    var line: Int
}

/// A note read, hashed and parsed, ready to be written. Holds no references to the file system.
struct ParsedNote: Sendable {
    var path: String
    var mtime: Double
    var size: Int
    var hash: String
    var title: String
    /// Without the `note62-id` key: the ID is in `stableID`, never a property of the note.
    var frontmatterJSON: String?
    /// A valid `note62-id`, in lowercase (docs/02).
    var stableID: String?
    /// `task_scope: local` in the frontmatter (docs/07): the tasks of the note are not part of any overview.
    var localTasks: Bool
    var frontmatterProblem: String?
    var aliases: [String]
    var body: String
    var headings: [IndexedHeading]
    var links: [ParsedLink]
    var tags: [ParsedTag]
    var tasks: [ParsedTask]
    /// The parts of the note that are embedded for the semantic search.
    var chunks: [NoteChunk]
}

enum NoteParser {
    /// Parses the note. Never fails: whatever is not valid is plain text (MarkdownKit).
    static func parse(text: String, path: String, mtime: Double, size: Int, hash: String) -> ParsedNote {
        let document = MarkdownDocument(text)
        let headings = document.headings.map {
            IndexedHeading(level: $0.level, text: $0.text, line: $0.location.line)
        }
        let fileName = Keys.stripNoteExtension(VaultPath.name(of: path))
        let title =
            document.frontmatter?.title
            ?? headings.first(where: { $0.level == 1 })?.text
            ?? fileName
        var tags = document.tags.map {
            ParsedTag(key: $0.key, name: $0.name, line: $0.location.line)
        }
        if let frontmatter = document.frontmatter {
            let line = frontmatter.entries.last { $0.key == "tags" }?.line ?? 0
            tags += frontmatter.tags.map {
                ParsedTag(key: $0.lowercased(), name: $0, line: line)
            }
        }
        return ParsedNote(
            path: path, mtime: mtime, size: size, hash: hash,
            title: title,
            frontmatterJSON: document.frontmatter.flatMap(frontmatterJSON),
            stableID: document.frontmatter?.noteID?.uuidString.lowercased(),
            localTasks: hasLocalTaskScope(document.frontmatter),
            frontmatterProblem: document.frontmatter?.error.map {
                "line \($0.line), column \($0.column): \($0.message)"
            },
            aliases: document.frontmatter?.aliases ?? [],
            // The ID is hidden from the user: the search neither finds it nor shows it in a snippet.
            body: NoteIdentity.blankingHiddenLines(text, frontmatter: document.frontmatter)
                .precomposedStringWithCanonicalMapping,
            headings: headings, links: links(of: document), tags: tags, tasks: tasks(in: text),
            chunks: NoteChunker.chunks(
                text: text.precomposedStringWithCanonicalMapping, title: title, headings: headings,
                skipThroughLine: document.frontmatter?.location.lines.upperBound))
    }

    private static func links(of document: MarkdownDocument) -> [ParsedLink] {
        document.links.compactMap(ParsedLink.init(_:))
    }

    /// Whether the line means something else on its own than in the note, which can only be so when it has a `%%`
    /// that is closed on a later line. The values of the task can be the same then, but the place where a new token
    /// would be written is not (`setPriority` must not write into the comment), so the lines are compared by what
    /// editing them does as well.
    private static func needsContext(_ item: TaskItem) -> Bool {
        guard item.source.contains("%%") else { return false }
        guard let alone = TaskItem.parse(line: item.source), TaskColumns(alone) == TaskColumns(item) else {
            return true
        }
        let edits: [(inout TaskItem) -> Void] = [
            { $0.setPriority(.low) },
            { $0.setDue(TaskDue(date: TaskDate(year: 2000, month: 1, day: 1)!)) },
            { $0.setDone(TaskDate(year: 2000, month: 1, day: 1)) },
        ]
        return edits.contains { edit in
            var left = alone
            var right = item
            edit(&left)
            edit(&right)
            return left.source != right.source
        }
    }

    private static func tasks(in text: String) -> [ParsedTask] {
        let items = TaskItem.parseAll(in: text)
        return items.map { item in
            ParsedTask(
                item: item,
                parentLine: item.parentIndex.flatMap { items.indices.contains($0) ? items[$0].lineNumber : nil },
                subtaskCount: item.subtaskCount, completedSubtaskCount: item.completedSubtaskCount,
                needsContext: needsContext(item))
        }
    }

    // MARK: Frontmatter as JSON

    /// Whether `task_scope` is the text `local` (any letter case, white space around it ignored). Values of other
    /// types (a list, a number, a map) are ignored, as with `task_area`.
    static func hasLocalTaskScope(_ frontmatter: Frontmatter?) -> Bool {
        guard case .string(let value)? = frontmatter?["task_scope"] else { return false }
        return value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "local"
    }

    /// A valid stable ID in the form the index stores (lowercase), the same rule as ``Frontmatter/noteID``.
    static func stableID(from text: String) -> String? {
        guard text.utf8.count == 36 else { return nil }
        return UUID(uuidString: text)?.uuidString.lowercased()
    }

    private static func frontmatterJSON(_ frontmatter: Frontmatter) -> String? {
        var object: [String: Any] = [:]
        for entry in frontmatter.entries where entry.key != Frontmatter.noteIDKey {
            object[entry.key] = json(entry.value)
        }
        return json(object: object)
    }

    static func json(object: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
            let data = try? JSONSerialization.data(
                withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func json(_ value: FrontmatterValue) -> Any {
        switch value {
        case .null: return NSNull()
        case .string(let text): return text
        case .integer(let number): return number
        case .double(let number): return number.isFinite ? number : String(number)
        case .bool(let flag): return flag
        case .date(_, let source): return source
        case .list(let items): return items.map(json)
        case .map(let entries): return entries.mapValues(json)
        }
    }
}
