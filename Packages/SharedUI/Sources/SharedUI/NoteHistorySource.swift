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

/// A commit that changed a note, as the history shows it.
public struct NoteHistoryCommit: Equatable, Sendable {
    public let id: String
    public let summary: String
    public let authorName: String
    public let date: Date

    public init(id: String, summary: String, authorName: String, date: Date) {
        self.id = id
        self.summary = summary
        self.authorName = authorName
        self.date = date
    }
}

/// The text of an earlier version, for the comparison with the current text.
public enum NoteHistoryText: Sendable, Equatable {
    case text(String)
    case missing
    case notText
    case tooLarge
}

/// What the history reads from the Git repository of a vault. Only the Mac has one: libgit2 is not built for iOS.
public protocol NoteHistoryRepository: Sendable {
    /// The commits that changed the file, newest first.
    func commits(of path: String) async -> [NoteHistoryCommit]
    /// Whether the text differs from the file in HEAD.
    func differsFromHead(_ path: String, current: String) async -> Bool
    func headText(of path: String) async -> NoteHistoryText
    func text(of path: String, commit: String) async -> NoteHistoryText
}
