import Foundation
import TasksKit

/// A note in the index. `id` is the stable identity of the note (docs/07): it survives renaming and moving the
/// file (the index recognizes a move by the content, an app passes it directly with
/// ``VaultIndexer/recordMove(from:to:)``). Lines are 0-based like in MarkdownKit.
public struct IndexedNote: Sendable, Hashable {
    public var id: UUID
    /// Path relative to the vault root, spelled as the file system spells it.
    public var path: String
    /// `title` of the frontmatter, else the first level 1 heading, else the file name without `.md`.
    public var title: String
    public var modified: Date
    public var size: Int
    /// SHA-256 of the text of the note as UTF-8 without a BOM (hex).
    public var hash: String
    /// The frontmatter as a JSON object (typed values, dates as written), nil without a frontmatter.
    public var frontmatterJSON: String?
    /// The shared stable ID from `id` in the frontmatter (docs/02), the same on every device, as written; nil when the
    /// note has none. Unlike `id` of this type it is written in the file. Two notes can have the same one (a copied
    /// file): ``VaultIndex/note(stableID:)`` gives the one whose path sorts first.
    public var stableID: String?
}

public struct IndexedHeading: Sendable, Hashable {
    public var level: Int
    public var text: String
    public var line: Int
}

public enum IndexedLinkKind: String, Sendable, Hashable {
    /// `[[Note]]`
    case wikilink
    /// `![[file.png]]`
    case embed
    /// `[text](path.md)`
    case markdown
    /// `![alt](path.png)`
    case image
}

/// What a link points to after resolution (docs/02, "Rozlišení cíle").
public enum LinkResolution: Sendable, Hashable {
    case note(UUID)
    /// A file of the vault that is not a note, by its path.
    case attachment(String)
    /// Nothing matches.
    case unresolved
    /// Several candidates are equally near (docs/02: an ambiguous link).
    case ambiguous
}

public struct IndexedLink: Sendable, Hashable {
    public var kind: IndexedLinkKind
    /// The target as written (without `#fragment`).
    public var target: String
    public var heading: String?
    public var blockID: String?
    public var line: Int
    public var resolution: LinkResolution
}

/// A link of a note that points to another note (or file).
public struct Backlink: Sendable, Hashable {
    public var source: IndexedNote
    public var link: IndexedLink
}

/// One use of a tag in a note: the key, the spelling of that use and the path of the note.
public struct TagUse: Sendable, Hashable {
    public var tag: String
    public var name: String
    public var path: String
}

public struct TagCount: Sendable, Hashable {
    /// The key: NFC and lower case (`#Zahrada` and `#zahrada` are one tag).
    public var tag: String
    /// The form used most often.
    public var name: String
    /// Number of notes with the tag.
    public var noteCount: Int
}

/// A text with the places a search matched.
public struct Snippet: Sendable, Hashable {
    public var text: String
    public var highlights: [Range<String.Index>]
}

public struct SearchHit: Sendable, Hashable {
    public var note: IndexedNote
    public var snippet: Snippet
    /// Smaller is better (SQLite `bm25`, the title counts five times more than the body).
    public var rank: Double
}

public struct IndexedAttachment: Sendable, Hashable {
    public var path: String
    public var name: String
    public var size: Int
    public var modified: Date
    /// `image`, `pdf`, `audio`, `video` or `other` by the extension.
    public var kind: String
}

/// A task with its stable identity.
public struct IndexedTask: Sendable, Hashable {
    /// The identity of the task (docs/07): `<note id>^<block id>` for a task with a block ID, else a UUID that the
    /// index assigned. Local to this index.
    public var id: String
    public var noteID: UUID
    public var notePath: String
    /// The stable ID of the note (its `id` key, docs/02), nil for a note without one. Shared by notes that are copies
    /// of each other.
    public var noteStableID: String?
    /// 0-based line.
    public var line: Int
    /// The task parsed from the stored line. `task.lineNumber` is 0 and the attached text is empty: the index
    /// keeps only the line, use `line` and `parentLine`.
    public var task: TaskItem
    /// Line of the parent task, nil for a top level task.
    public var parentLine: Int?
    public var subtaskCount: Int
    public var completedSubtaskCount: Int

    /// The identity of the task within its note: `^<block id>` for a task with a block ID, else ``id`` (a UUID the
    /// index assigned). Together with ``noteStableID`` it names the task across renames and moves.
    public var idInNote: String {
        guard let caret = id.firstIndex(of: "^") else { return id }
        return String(id[caret...])
    }
}

public struct IndexedTaskGroup: Sendable, Hashable {
    public var kind: TaskGroupKind
    public var tasks: [IndexedTask]
}

/// A problem found while indexing. Never fails the indexing.
public struct IndexIssue: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        /// A symbolic link that is not followed.
        case symbolicLink
        /// A file or folder that cannot be read.
        case unreadable
        /// A note that is not valid UTF-8 (not indexed).
        case notUTF8
        /// A folder visited under another path.
        case duplicateDirectory
        /// A note with an invalid frontmatter (indexed, with empty properties).
        case invalidFrontmatter
    }

    public var path: String
    public var kind: Kind
    public var message: String
}

public struct IndexStats: Sendable, Hashable {
    public var notes: Int
    public var attachments: Int
    public var links: Int
    public var unresolvedLinks: Int
    public var tags: Int
    public var tasks: Int
    public var issues: Int
}

/// What one indexing run did.
public struct IndexReport: Sendable, Hashable {
    /// Notes that are new in the index.
    public var added = 0
    /// Notes whose content changed.
    public var updated = 0
    /// Notes recognized as moved or renamed (their identity was kept).
    public var moved = 0
    public var removed = 0
    /// Notes that could not be indexed (unreadable, not UTF-8).
    public var problems = 0
    public var attachmentsChanged = 0
    /// Files whose recognized text was forgotten because no note of the index uses them any more.
    public var attachmentTextRemoved = 0
    public var duration: TimeInterval = 0

    public init() {}

    public var changedAnything: Bool {
        added + updated + moved + removed + problems + attachmentsChanged + attachmentTextRemoved > 0
    }
}

/// How far a run of the indexer is. Reported while the run goes on, so an app can show it.
public struct IndexProgress: Sendable, Hashable {
    public enum Phase: Sendable, Hashable {
        /// Listing the files and comparing them with the index.
        case scanning
        /// Reading, parsing and writing the changed notes (`processed` of `total`).
        case writing
    }

    public var phase: Phase
    /// Files done in this run.
    public var processed: Int
    /// Files this run has to do (known after the scan).
    public var total: Int
    /// Files of this run that could not be indexed so far.
    public var problems: Int

    public init(phase: Phase, processed: Int = 0, total: Int = 0, problems: Int = 0) {
        self.phase = phase
        self.processed = processed
        self.total = total
        self.problems = problems
    }
}

/// Failures of the index. Problems with a single file are ``IndexIssue``s, not errors.
public enum IndexError: Error, Equatable, Sendable {
    /// The index cannot be used and (in the read-only mode) cannot be rebuilt.
    case unavailable(String)
    /// The database is damaged; close it and ``VaultIndex/open(vault:directory:mode:)`` again, which rebuilds it.
    case corrupted(String)
    /// SQLite lacks FTS5 or the `unicode61 remove_diacritics 2` tokenizer.
    case missingCapability(String)
    case database(String)
}

extension IndexError: LocalizedError {
    /// A readable message; the detail of the database stays in ``failureReason``.
    public var errorDescription: String? {
        switch self {
        case .unavailable: indexText("The search index is not available.")
        case .corrupted: indexText("The search index is damaged and has to be rebuilt.")
        case .missingCapability: indexText("This system lacks a feature the search index needs.")
        case .database: indexText("The search index could not be read or written.")
        }
    }

    // `String(localized:)` is not in Foundation on Linux (the core packages build there too): English there.
    #if canImport(Darwin)
    private func indexText(_ key: String.LocalizationValue) -> String { String(localized: key) }
    #else
    private func indexText(_ key: String) -> String { key }
    #endif

    public var failureReason: String? {
        switch self {
        case .unavailable(let detail), .corrupted(let detail), .missingCapability(let detail), .database(let detail):
            detail
        }
    }
}
