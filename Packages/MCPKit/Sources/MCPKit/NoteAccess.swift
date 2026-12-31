import Foundation
import IndexKit
import VaultKit

/// What the read-only note tools work on and the limits they keep.
public struct NoteToolsConfiguration: Sendable {
    public var vault: Vault
    public var index: VaultIndex
    /// Folders the user excluded from agents (docs/08, "Soukromí"): not listed, not searched, not readable.
    public var excludedFolders: [String]
    /// Page size when the caller gives no `limit`, and the largest page.
    public var defaultLimit = 20
    public var maxLimit = 100
    /// `read_note` returns at most this many characters (the default, and the largest value a caller may ask for).
    public var defaultNoteCharacters = 20_000
    public var maxNoteCharacters = 100_000
    /// Files above this size are not read at all.
    public var maxFileBytes = 8 * 1_048_576
    /// The text of one `read_note` result is cut so that its serialized form stays below this many bytes (the
    /// default leaves room for the other fields below the 256 KiB result limit of the server).
    public var maxResultBytes = MCPLimits().maxToolOutputBytes - 8_192
    /// The embedding model of this host, for `search_notes` in the `semantic` mode. Nil where there is none (the
    /// Linux `note62d`): the mode is then refused with a message that says so.
    public var embedder: (any TextEmbedder)?
    /// Whether `semantic` also looks at the text recognized in images and PDFs; false while the host has the search
    /// by meaning switched off.
    public var searchesAttachmentText = true
    /// A search snippet is cut to this many characters.
    public var maxSnippetCharacters = 300
    /// The current time, for the "today" of the task views.
    public var clock: @Sendable () -> Date = { Date() }
    public var timeZone: TimeZone = .current
    /// Whether the results give programs a `link` that opens the note in the app. Not where the ID of the vault is not
    /// the one the devices know (`note62d`).
    public var linksNotes: Bool
    /// How the user sorts the favorites.
    public var favoriteOrder: @Sendable () -> FavoriteOrder = { .custom }
    /// The permission "Journals: names and new entries" of the caller (ADR 0015): it may list the journals closed to
    /// agents by name and add entries to them, never read them. Only a client the user allowed it to has it.
    public var mayAddToJournals = false

    public init(vault: Vault, index: VaultIndex, excludedFolders: [String] = [], linksNotes: Bool = true) {
        self.vault = vault
        self.index = index
        self.linksNotes = linksNotes
        self.excludedFolders = excludedFolders
    }
}

/// The names of the locked files of folders, listed once for as long as a folder does not change: a search asks for
/// every hit.
private final class LockedNames: @unchecked Sendable {
    private let lock = NSLock()
    private var folders: [String: (changed: Date, names: Set<String>)] = [:]

    /// The names (in their comparable form) that end with the suffix of a locked file.
    func names(in folder: URL) -> Set<String> {
        let changed = (try? FileManager.default.attributesOfItem(atPath: folder.path))?[.modificationDate] as? Date
        if let changed, let known = lock.withLock({ folders[folder.path] }), known.changed == changed {
            return known.names
        }
        let all = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let names = Set(all.map(NoteAccess.key).filter { $0.hasSuffix(Vault.lockedSuffix) })
        // A folder changed a moment ago may change again within the same tick of its date: not remembered.
        if let changed, changed.timeIntervalSinceNow < -2 {
            lock.withLock { folders[folder.path] = (changed, names) }
        }
        return names
    }
}

/// The one place that decides what an agent may see (docs/08 and docs/16). Every tool asks it for every path
/// before the path appears in a result.
///
/// Hidden, and indistinguishable from "does not exist": ignored items (`IgnoreRules`), `.note62/`, the trash and
/// the folders excluded from agents and the journals closed to them (`JournalAgentAccess`; a mark that cannot be read
/// closes the whole vault). Locked notes (`*.md.n62lock`) are listed by name only, as docs/16 wants
/// ("Název souboru zůstává viditelný"), their content is never read, and every tool that would need it says
/// the note is locked. Locked notes are not in the index, so search, backlinks and tasks never contain them.
public struct NoteAccess: Sendable {
    let vault: Vault
    let excluded: [String]
    private let journals: JournalAgentAccess
    private let locks = LockedNames()

    public init(configuration: NoteToolsConfiguration) {
        self.init(vault: configuration.vault, excludedFolders: configuration.excludedFolders)
    }

    public init(vault: Vault, excludedFolders: [String]) {
        self.vault = vault
        journals = JournalAgentAccess(vault: vault)
        excluded = excludedFolders.map { Self.key(VaultPath.components($0).joined(separator: "/")) }
            .filter { !$0.isEmpty }
    }

    var hasExclusions: Bool {
        let closed = journals.closed()
        return !excluded.isEmpty || !closed.folders.isEmpty || closed.isWholeVault
    }

    /// Throws what the caller is told while the marks of the journals cannot be read: an empty result would say that
    /// the vault is empty.
    func requireReadableJournals() throws {
        if journals.closed().isWholeVault { throw ToolError(JournalAgentAccess.unreadableMessage) }
    }

    static func isLocked(_ path: String) -> Bool {
        path.lowercased().hasSuffix(".n62lock")
    }

    static func isNote(_ path: String) -> Bool {
        path.lowercased().hasSuffix(".md")
    }

    func isHidden(_ path: String, isDirectory: Bool = false) -> Bool {
        journals.isClosed(path) || isExcluded(path, isDirectory: isDirectory)
    }

    /// Hidden for another reason than a journal.
    func isExcluded(_ path: String, isDirectory: Bool = false) -> Bool {
        if vault.isExcluded(path, isDirectory: isDirectory) { return true }
        // macOS volumes are usually case-insensitive and treat canonically equivalent names as one, so
        // `resources/x.md` opens a file in an excluded `Resources`. Compare in a spelling-free form.
        let comparable = Self.key(path)
        return excluded.contains { VaultPath.isDescendant(comparable, of: $0) }
            // Also a folder of the list that was renamed or moved outside the app.
            || ExcludedFolderMemory.covers(path, root: vault.rootURL, listed: excluded)
    }

    /// A path without case and Unicode normalization differences, only for comparing against the exclusions.
    public static func key(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased().precomposedStringWithCanonicalMapping
    }

    /// Is there a locked note next to the plain file at `path`, under any case or Unicode spelling of its name? The
    /// plain text is then a leftover of the locked note and its content is not for an agent.
    func hasLockedTwin(_ path: String) -> Bool {
        let parent = VaultPath.parent(of: path)
        let folder = parent.isEmpty ? vault.rootURL : vault.rootURL.appendingPathComponent(parent, isDirectory: true)
        return locks.names(in: folder).contains(Self.key((path as NSString).lastPathComponent + Vault.lockedSuffix))
    }

    /// Does the vault hold a locked note at all? Then what the index counts may include leftovers.
    func hasLockedNotes() -> Bool {
        let files = FileManager.default.enumerator(atPath: vault.rootURL.path)
        while let path = files?.nextObject() as? String {
            if path.lowercased().hasSuffix(".md" + Vault.lockedSuffix) { return true }
        }
        return false
    }

    /// A note that may appear in results.
    func canList(_ path: String) -> Bool {
        !isHidden(path)
    }

    /// A note whose indexed content (title, snippet, task text, link) may be returned. The index can be behind
    /// the disk, so this looks at the disk: the note must still exist as a plain file, must not have been locked
    /// since (`X.md` replaced by `X.md.n62lock`) and must not carry a locked payload.
    public func canReveal(_ path: String) -> Bool {
        guard canList(path), !Self.isLocked(path), let url = try? vault.url(for: path) else { return false }
        guard let type = try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType,
            type == .typeRegular
        else { return false }
        if hasLockedTwin(path) { return false }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        // The header can follow a UTF-8 byte order mark.
        let bom = Data([0xEF, 0xBB, 0xBF])
        var head = (try? handle.read(upToCount: 8 + bom.count)) ?? Data()
        if head.starts(with: bom) { head = head.dropFirst(bom.count) }
        return !head.starts(with: Data("N62LOCK ".utf8))
    }

    /// True when `path` is `folder` or below it, compared like the exclusions (case and Unicode spelling aside).
    static func isInFolder(_ path: String, _ folder: String) -> Bool {
        VaultPath.isDescendant(key(path), of: key(folder))
    }

    /// The folder of an exclusion given on a command line: a plain vault-relative path without `.` or `..`.
    public static func validatedExclusion(_ argument: String) throws -> String {
        let parts = VaultPath.components(argument)
        if argument.hasPrefix("/") || parts.isEmpty || parts.contains(".") || parts.contains("..") {
            throw ToolError("Invalid excluded folder '\(argument)': use a vault-relative folder without '.' or '..'.")
        }
        return parts.joined(separator: "/")
    }

    /// Normalizes a folder argument: no leading or trailing slashes, no `.` or `..`. The empty string is the root.
    /// What is in the vault in the other Unicode form is returned as the disk spells it.
    func folder(_ argument: String?) throws -> String {
        guard let argument else { return "" }
        let parts = VaultPath.components(argument)
        if parts.contains(".") || parts.contains("..") {
            throw ToolError("Invalid folder: '..' and '.' are not allowed.")
        }
        return vault.existingSpelling(of: parts.joined(separator: "/"))
    }

    /// Normalizes the path of a note argument.
    func notePath(_ argument: String) throws -> String {
        let path = try folder(argument)
        guard !path.isEmpty else { throw ToolError("Invalid path.") }
        return path
    }
}

extension MCPTool {
    /// The tool, which fails with the reason while the marks of the journals cannot be read.
    func needingJournals(_ access: NoteAccess) -> MCPTool {
        var tool = self
        let handler = handler
        tool.handler = { arguments in
            try access.requireReadableJournals()
            return try await handler(arguments)
        }
        return tool
    }
}

/// `limit` and `cursor` of the paged tools. The cursor is the offset of the next item; it only has to be
/// understood by this server.
struct Paging {
    let limit: Int
    let offset: Int
    /// Larger offsets are refused, so `offset + limit` can never overflow.
    static let maxOffset = 1_000_000_000

    init(_ arguments: ToolArguments, configuration: NoteToolsConfiguration) throws {
        limit = try arguments.int("limit", in: 1...configuration.maxLimit) ?? configuration.defaultLimit
        if let cursor = try arguments.string("cursor") {
            guard cursor.hasPrefix("o"), let value = Int(cursor.dropFirst()), (0...Self.maxOffset).contains(value)
            else {
                throw ToolError("Invalid cursor. Use the 'nextCursor' of a previous result.")
            }
            offset = value
        } else {
            offset = 0
        }
    }

    /// The page of `items` and the cursor of the next one (nil on the last page).
    func slice<T>(_ items: [T]) -> (page: [T], next: String?) {
        guard offset < items.count else { return ([], nil) }
        let end = min(items.count, offset + limit)
        return (Array(items[offset..<end]), end < items.count ? "o\(end)" : nil)
    }

    static let cursorProperty: JSONValue = [
        "type": "string", "description": "The 'nextCursor' of the previous result, to get the next page.",
    ]

    static func limitProperty(_ configuration: NoteToolsConfiguration) -> JSONValue {
        [
            "type": "integer", "minimum": 1, "maximum": .int(configuration.maxLimit),
            "description": "Items per page (default \(configuration.defaultLimit)).",
        ]
    }
}

func objectSchema(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
    var schema: [String: JSONValue] = [
        "type": "object", "properties": .object(properties), "additionalProperties": false,
    ]
    if !required.isEmpty { schema["required"] = .array(required.map { .string($0) }) }
    return .object(schema)
}

extension Date {
    var isoString: String { ISO8601Format() }
}

func pageResult(
    _ items: [JSONValue], next: String?, extra: [String: JSONValue] = [:], structuredOnly: Set<String> = []
) -> ToolOutput {
    var result = extra
    result["items"] = .array(items)
    if let next { result["nextCursor"] = .string(next) }
    var output = ToolOutput(.object(result))
    output.structuredOnly = structuredOnly
    return output
}
