import Foundation

/// Tells whether a folder lies in a Git repository (docs/06, issue 592).
///
/// Only the names are looked at: the folder, then each folder above it, is asked whether it holds an entry called
/// `.git`. A folder is a normal repository, a file is a linked worktree or a submodule (its content points to the
/// real repository). The entry is never opened or read, so this works without any access to the repository itself.
public enum GitRepositoryLocator {
    private static let name = ".git"

    /// The nearest folder at or above `folder` that has a `.git` entry, `nil` when there is none.
    /// - Parameter ceiling: the highest folder to look at (tests keep the search inside a temporary folder);
    ///   `nil` goes up to the root of the file system.
    public static func repositoryRoot(containing folder: URL, ceiling: URL? = nil) -> URL? {
        var current = folder.standardizedFileURL
        let top = ceiling?.standardizedFileURL.path
        while true {
            if hasGitEntry(current) { return current }
            if current.path == top { return nil }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path { return nil }
            current = parent
        }
    }

    /// The entry itself counts, not what it points to: a broken link named `.git` is an entry too.
    private static func hasGitEntry(_ folder: URL) -> Bool {
        var info = stat()
        return lstat(folder.appendingPathComponent(name).path, &info) == 0
    }
}
