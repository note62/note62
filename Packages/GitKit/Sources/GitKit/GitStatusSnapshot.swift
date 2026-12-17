import Foundation

extension GitHead {
    /// What the status bar shows: the branch, or the first 7 digits of the commit when HEAD is detached.
    public var displayName: String {
        switch self {
        case .branch(let name): name
        case .unborn(let branch): branch
        case .detached(let commit): String(commit.prefix(7))
        }
    }

    public var isDetached: Bool {
        if case .detached = self { return true }
        return false
    }
}

/// How many files are in each state.
public struct GitStatusCounts: Equatable, Sendable {
    public var modified = 0
    public var added = 0
    public var deleted = 0
    public var conflicted = 0

    public init(modified: Int = 0, added: Int = 0, deleted: Int = 0, conflicted: Int = 0) {
        self.modified = modified
        self.added = added
        self.deleted = deleted
        self.conflicted = conflicted
    }

    public var total: Int { modified + added + deleted + conflicted }
    public var isClean: Bool { total == 0 }
}

/// Everything the window shows about the repository at one moment: HEAD and the changed files of the vault, with the
/// marks for the tree worked out once (a lookup per row, not a search through all files).
public struct GitStatusSnapshot: Equatable, Sendable {
    public let head: GitHead
    public let files: [GitFileStatus]
    public let counts: GitStatusCounts
    private let fileMarks: [String: GitFileState]
    private let folderMarks: [String: GitFileState]

    public init(head: GitHead, files: [GitFileStatus]) {
        self.head = head
        self.files = files
        var counts = GitStatusCounts()
        var fileMarks: [String: GitFileState] = [:]
        var folderMarks: [String: GitFileState] = [:]
        for file in files {
            switch file.state {
            case .modified: counts.modified += 1
            case .added: counts.added += 1
            case .deleted: counts.deleted += 1
            case .conflicted: counts.conflicted += 1
            }
            let path = Self.key(file.path)
            fileMarks[path] = file.state
            // A folder with a deleted file inside is changed; the file itself is no longer in the tree.
            let folderState: GitFileState = file.state == .deleted ? .modified : file.state
            // Split by scalar: a name that starts with a combining mark must not glue to the "/" before it.
            var parts = path.unicodeScalars.split(separator: "/").map { String(String.UnicodeScalarView($0)) }
            parts.removeLast()
            var folder = ""
            for part in parts {
                folder = folder.isEmpty ? part : folder + "/" + part
                if Self.rank(folderState) > Self.rank(folderMarks[folder]) { folderMarks[folder] = folderState }
            }
        }
        self.counts = counts
        self.fileMarks = fileMarks
        self.folderMarks = folderMarks
    }

    /// The mark of a file of the tree, `nil` for an unchanged one.
    public func mark(forFile path: String) -> GitFileState? { fileMarks[Self.key(path)] }

    /// The mark of a folder: the strongest state of the files below it (conflicted, modified, added), `nil` when
    /// nothing in it changed.
    public func mark(forFolder path: String) -> GitFileState? { folderMarks[Self.key(path)] }

    private static func key(_ path: String) -> String { path.precomposedStringWithCanonicalMapping }

    private static func rank(_ state: GitFileState?) -> Int {
        switch state {
        case .conflicted?: 4
        case .modified?: 3
        case .added?: 2
        case .deleted?: 1
        case nil: 0
        }
    }

    /// Reads HEAD and the status; the two reads run one after the other off the caller's thread.
    public static func read(from reader: any GitStateReading) async throws -> GitStatusSnapshot {
        let head = try await reader.head()
        let files = try await reader.status()
        return GitStatusSnapshot(head: head, files: files)
    }
}
