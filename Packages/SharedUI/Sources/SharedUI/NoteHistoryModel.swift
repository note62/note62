import AgentKit
import Foundation
import Observation
import SyncKit
import VaultKit

/// One earlier version of a note in the list of the history.
public struct HistoryEntry: Identifiable, Equatable, Sendable {
    public enum Origin: Equatable, Sendable {
        /// The note as it is now against HEAD of Git.
        case uncommitted
        case commit(String)
        case saved(HistoryVersion)
    }

    public let id: String
    public let origin: Origin
    public let title: String
    public let detail: String
    public let date: Date?
}

/// What the history shows for the selected entry.
public enum HistoryComparison: Equatable, Sendable {
    case none
    case loading
    case rows([HistoryDiffRow])
    case same
    case notText
    case tooLarge
    case missing
}

/// The history of one note (#592, part 2c): the saved versions of the app and, on the Mac, the commits of Git, with
/// the comparison of a chosen version (or of the uncommitted changes) with the text of the note. It writes nothing; a
/// version is restored by ``VaultSession/restoreNote(at:to:)``.
@MainActor
@Observable
public final class NoteHistoryModel: Identifiable {
    public private(set) var sources: [NoteHistorySource] = []
    public var source: NoteHistorySource? {
        didSet { if source != oldValue { selection = nil; comparison = .none } }
    }
    public private(set) var entries: [NoteHistorySource: [HistoryEntry]] = [:]
    public private(set) var comparison = HistoryComparison.none
    /// The text of the selected version as it was stored (what "Copy Version Text" copies).
    public private(set) var versionText: String?
    /// Whether restoring the selected version would change the note ("Restore This Version" is off otherwise).
    public private(set) var changesNote = false
    public private(set) var isLoading = true
    public var selection: String? {
        didSet { if selection != oldValue { compare() } }
    }

    /// The path of the note.
    public let path: String
    private let currentText: String
    private let repository: (any NoteHistoryRepository)?
    private let historyDirectory: URL
    @ObservationIgnored private var compareTask: Task<Void, Never>?

    /// `currentText` is the text the versions are compared with, in the form of the editor (LF, no BOM): for an open
    /// note the text of the editor, with what is not saved yet. `historyDirectory` is the history folder of the vault.
    public init(
        path: String, currentText: String, historyDirectory: URL,
        repository: (any NoteHistoryRepository)? = nil
    ) {
        self.path = path
        self.currentText = currentText
        self.historyDirectory = historyDirectory
        self.repository = repository
    }

    public var shownEntries: [HistoryEntry] { source.flatMap { entries[$0] } ?? [] }

    public func load() async {
        isLoading = true
        defer { isLoading = false }
        // A locked note keeps only sealed copies in the history and an encrypted file in Git: nothing to compare.
        guard !LockedNoteName.isLocked(VaultPath.name(of: path)) else { return }
        let path = path
        let saved = ((try? await Self.history(historyDirectory).versions(of: path)) ?? [])
        var commits: [NoteHistoryCommit] = []
        var uncommitted = false
        if let repository {
            commits = await repository.commits(of: path)
            if !commits.isEmpty { uncommitted = await repository.differsFromHead(path, current: currentText) }
        }
        entries[.app] = saved.map { version in
            HistoryEntry(
                id: "app:" + version.id, origin: .saved(version),
                title: version.time.formatted(date: .abbreviated, time: .shortened), detail: Self.detail(of: version),
                date: version.time)
        }
        var gitEntries = commits.map { commit in
            HistoryEntry(
                id: "git:" + commit.id, origin: .commit(commit.id), title: commit.summary,
                detail: commit.authorName + " · " + commit.date.formatted(date: .abbreviated, time: .shortened),
                date: commit.date)
        }
        if uncommitted {
            gitEntries.insert(
                HistoryEntry(
                    id: "git:head", origin: .uncommitted, title: String(localized: "Uncommitted changes"),
                    detail: String(localized: "Compared with the last commit"), date: nil), at: 0)
        }
        entries[.git] = gitEntries
        sources = NoteHistorySource.available(
            appVersions: saved.count, gitCommits: commits.count, repositoryAvailable: repository != nil)
        source = NoteHistorySource.preferred(from: sources)
    }

    /// The device, and the program with a token of its own whose write replaced this text (docs/08).
    private static func detail(of version: HistoryVersion) -> String {
        guard let client = version.client else { return version.device }
        return version.device + " · " + String(localized: "Replaced by \(client)")
    }

    private func compare() {
        compareTask?.cancel()
        versionText = nil
        changesNote = false
        guard let selection, let entry = shownEntries.first(where: { $0.id == selection }) else {
            comparison = .none
            return
        }
        comparison = .loading
        let path = path
        let current = currentText
        let repository = repository
        let directory = historyDirectory
        compareTask = Task {
            let loaded = await Self.text(of: entry, path: path, repository: repository, directory: directory)
            guard !Task.isCancelled else { return }
            switch loaded {
            case .text(let old):
                versionText = old
                // A version that cannot take the ID counts as a change: restoring then says why it cannot be done.
                let restored = NoteRestoreText.restored(old, over: current, at: path)
                changesNote =
                    restored.map { !NoteRestoreText.same($0, NoteText.normalized(current, at: path)) } ?? true
                if HistoryDiff.isTooLong(old) || HistoryDiff.isTooLong(current) {
                    comparison = .tooLarge
                    return
                }
                // The note is in the form of the editor (LF, no BOM): the version is brought to it for the comparison.
                let rows = await Task.detached {
                    HistoryDiff.rows(old: NoteText.withLineFeeds(old), new: current)
                }.value
                guard !Task.isCancelled else { return }
                comparison = rows.map { .rows($0) } ?? .same
            case .missing: comparison = .missing
            case .notText: comparison = .notText
            case .tooLarge: comparison = .tooLarge
            }
        }
    }

    private static func history(_ directory: URL) -> StoredVersionHistory {
        StoredVersionHistory(storage: FileVersionHistoryStorage(directory: directory), deviceName: "")
    }

    private static func text(
        of entry: HistoryEntry, path: String, repository: (any NoteHistoryRepository)?, directory: URL
    ) async -> NoteHistoryText {
        switch entry.origin {
        case .uncommitted:
            return await repository?.headText(of: path) ?? .missing
        case .commit(let hash):
            return await repository?.text(of: path, commit: hash) ?? .missing
        case .saved(let version):
            guard version.size <= Int64(HistoryDiff.maxBytes) else { return .tooLarge }
            guard let data = try? await history(directory).data(for: version) else { return .missing }
            return String(data: data, encoding: .utf8).map { .text($0) } ?? .notText
        }
    }
}

extension VaultSession {
    /// Whether "Version History…" is offered for the file: not for a locked note (as on the Mac, where its history
    /// button is not there), and only when the session keeps a history.
    public func offersHistory(for path: String) -> Bool {
        versionHistoryDirectory != nil && !isLockedPath(path)
    }

    /// The history of a note, compared with the text of the editor when the note is open (also what is not saved
    /// yet) and with the file otherwise; `nil` when the note has no history to offer. Throws when a closed note
    /// cannot be read.
    public func noteHistory(for path: String) async throws -> NoteHistoryModel? {
        guard offersHistory(for: path), let directory = versionHistoryDirectory else { return nil }
        let current: String
        if let open = openNote, open.path == path {
            current = open.text
        } else {
            let vault = vault
            current = try await OffMain.job { NoteText.withLineFeeds(try vault.readNote(at: path)) }.value
        }
        // The note may have been locked while it was read.
        guard keepsHistoryShown(of: path) else { return nil }
        return NoteHistoryModel(path: path, currentText: current, historyDirectory: directory)
    }

    /// False once the plain note is gone: it was locked with a password (or moved or deleted), and a history that
    /// is shown has to close (docs/16).
    public func keepsHistoryShown(of path: String) -> Bool {
        root.item(at: path) != nil && !isLockedPath(path)
    }
}
