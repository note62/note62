import Foundation

/// Where the versions of a note come from (#592, part 2c): the own history of the app (snapshots on save and before
/// a synchronization, docs/06) or the commits of Git.
public enum NoteHistorySource: String, CaseIterable, Sendable {
    case app
    case git

    /// The sources that have something to show for the note. The own history is first because it is the one every
    /// vault has; Git only counts when the vault is in a readable repository and the file has a commit.
    public static func available(appVersions: Int, gitCommits: Int, repositoryAvailable: Bool) -> [NoteHistorySource] {
        var result: [NoteHistorySource] = []
        if appVersions > 0 { result.append(.app) }
        if repositoryAvailable && gitCommits > 0 { result.append(.git) }
        return result
    }

    /// The source shown first: Git when the file is under version control (its commits are what the user made on
    /// purpose), otherwise the own history.
    public static func preferred(from sources: [NoteHistorySource]) -> NoteHistorySource? {
        sources.contains(.git) ? .git : sources.first
    }
}

/// The current file against the last version in Git (HEAD).
public enum GitHeadComparison: Equatable, Sendable {
    /// No repository commit has the file (untracked, new, or a repository without a commit).
    case notInHead
    /// The text is the same as in HEAD.
    case unchanged
    /// The text of HEAD, to be compared with the current one.
    case differs(headText: String)
    /// HEAD holds something that is not UTF-8 text.
    case notText
    /// HEAD holds a file above the limit that was asked for.
    case tooLarge

    /// Reads the file at HEAD and compares it with `current`. Line ends are compared as they are: a file saved with
    /// other line ends than Git has shows as changed, which is what `git diff` says too.
    /// `normalize` brings the stored text to the form of `current` (the editor works with `\n` and no BOM, the file in
    /// Git may have CRLF), so that an unchanged note does not look changed.
    public static func compare(
        reader: any GitStateReading, path: String, current: String, maxBytes: Int = 2_000_000,
        normalize: @Sendable (String) -> String = { $0 }
    ) async throws -> GitHeadComparison {
        let data: Data?
        do {
            data = try await reader.contents(of: path, at: .head, maxBytes: maxBytes)
        } catch GitError.tooLarge(_) {
            return .tooLarge
        }
        guard let data else { return .notInHead }
        guard let text = String(data: data, encoding: .utf8) else { return .notText }
        return normalize(text) == current ? .unchanged : .differs(headText: text)
    }
}

/// The text of one commit of a file, for the comparison with the current text.
public enum GitVersionText: Equatable, Sendable {
    case text(String)
    /// The commit does not hold the file (it was deleted there).
    case missing
    case notText
    case tooLarge

    public static func load(
        reader: any GitStateReading, path: String, commit: String, maxBytes: Int = 2_000_000
    ) async throws -> GitVersionText {
        let data: Data?
        do {
            data = try await reader.contents(of: path, at: .commit(commit), maxBytes: maxBytes)
        } catch GitError.tooLarge(_) {
            return .tooLarge
        }
        guard let data else { return .missing }
        guard let text = String(data: data, encoding: .utf8) else { return .notText }
        return .text(text)
    }
}
