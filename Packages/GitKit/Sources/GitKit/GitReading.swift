import Foundation

/// Where HEAD of a repository points.
public enum GitHead: Equatable, Sendable {
    /// On a branch (short name, e.g. `main`).
    case branch(String)
    /// A branch without any commit yet (`git init`); the name is the branch the first commit will create.
    case unborn(branch: String)
    /// Detached HEAD at the given commit (full hash).
    case detached(commit: String)
}

/// State of one file relative to HEAD and the index, reduced to what a note app shows.
public enum GitFileState: Hashable, Sendable {
    /// Content or type differs from HEAD (staged or not).
    case modified
    /// Not in HEAD: untracked or newly added to the index.
    case added
    /// In HEAD, gone from the working tree or the index.
    case deleted
    /// Unmerged paths of a failed merge, rebase or stash pop.
    case conflicted
}

/// A changed file. `path` is relative to the vault, `/`-separated, in the spelling Git stores.
public struct GitFileStatus: Hashable, Sendable {
    public let path: String
    public let state: GitFileState

    public init(path: String, state: GitFileState) {
        self.path = path
        self.state = state
    }
}

/// One commit of a file's history.
public struct GitCommit: Equatable, Sendable {
    /// Full hash (40 hex digits for SHA-1 repositories).
    public let id: String
    public let authorName: String
    public let authorEmail: String
    public let date: Date
    /// First line of the message.
    public let summary: String
    /// Whole message.
    public let message: String

    public init(id: String, authorName: String, authorEmail: String, date: Date, summary: String, message: String) {
        self.id = id
        self.authorName = authorName
        self.authorEmail = authorEmail
        self.date = date
        self.summary = summary
        self.message = message
    }
}

/// Which version of a file to read.
public enum GitRevision: Equatable, Sendable {
    case head
    /// A commit by hash (4 to 40 hex digits; an abbreviation must be unambiguous).
    case commit(String)
}

public enum GitError: Error, Equatable, Sendable {
    /// The library failed (code and message of libgit2).
    case library(code: Int32, message: String)
    /// A revision that is not a hash, or a path that leaves the vault.
    case invalidArgument(String)
    /// A file version bigger than the limit that was asked for.
    case tooLarge(bytes: Int)
}

/// Read-only view of the Git repository a vault lives in (docs/01-architektura.md, #592). Nothing here writes to the
/// repository (not even the index). Every call runs off the caller's thread, so the main thread never waits for
/// a big status. The protocol is the seam that keeps libgit2 replaceable.
public protocol GitStateReading: Sendable {
    /// The repository root (work tree), which may be a parent of the vault.
    var repositoryRoot: URL { get }

    func head() async throws -> GitHead

    /// Changed files inside the vault, relative to it. Files ignored by `.gitignore` are left out; unchanged files
    /// are not listed.
    func status() async throws -> [GitFileStatus]

    /// Commits that changed the file, newest first (at most `limit`). Renames are not followed.
    func history(of path: String, limit: Int) async throws -> [GitCommit]

    /// Bytes of the file as stored in Git (no line-end or other filters applied), `nil` when the version has no such
    /// file (or the repository has no commit yet). Throws `tooLarge` above `maxBytes`.
    func contents(of path: String, at revision: GitRevision, maxBytes: Int) async throws -> Data?
}

/// Finds the repository of a vault.
public protocol GitRepositoryLocating: Sendable {
    /// The repository the vault folder belongs to: the folder itself or any parent holds `.git`. `nil` when there is
    /// none, when it is bare, or when it cannot be read (e.g. a parent folder outside the sandbox grant).
    func repository(forVault vault: URL) async -> (any GitStateReading)?
}
