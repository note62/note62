import AgentKit
import Foundation
import GitKit
import Observation
import SharedUI
import SyncKit
import VaultKit

/// One earlier version of the open note in the list of the history.
struct HistoryEntry: Identifiable, Equatable {
    enum Origin: Equatable {
        /// The note as it is now against HEAD of Git.
        case uncommitted
        case commit(String)
        case saved(HistoryVersion)
    }

    let id: String
    let origin: Origin
    let title: String
    let detail: String
    let date: Date?
}

/// What the history shows for the selected entry.
enum HistoryComparison: Equatable {
    case none
    case loading
    case rows([HistoryDiffRow])
    case same
    case notText
    case tooLarge
    case missing
}

/// The history of the open note (#592, part 2c): the commits of Git next to the saved versions of the app, and the
/// comparison of a chosen version (or of the uncommitted changes) with the text of the note. Read-only: it restores
/// nothing and writes nothing to the repository.
@MainActor
@Observable
final class NoteHistoryModel {
    private(set) var sources: [NoteHistorySource] = []
    var source: NoteHistorySource? {
        didSet { if source != oldValue { selection = nil; comparison = .none } }
    }
    private(set) var entries: [NoteHistorySource: [HistoryEntry]] = [:]
    private(set) var comparison = HistoryComparison.none
    private(set) var versionText: String?
    private(set) var isLoading = true
    var selection: String? {
        didSet { if selection != oldValue { compare() } }
    }

    private let path: String
    private let currentText: String
    private let git: GitStateModel?
    private let applicationSupport: URL
    private let vaultID: UUID
    @ObservationIgnored private var compareTask: Task<Void, Never>?

    init(path: String, currentText: String, vaultID: UUID, git: GitStateModel?) {
        self.path = path
        self.currentText = currentText
        self.vaultID = vaultID
        self.git = git
        applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    var shownEntries: [HistoryEntry] { source.flatMap { entries[$0] } ?? [] }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        let path = path
        let reader = git?.repositoryReader
        let history = StoredVersionHistory(
            storage: FileVersionHistoryStorage(
                directory: VaultSupportFolders.history(applicationSupport: applicationSupport, vaultID: vaultID)),
            deviceName: "")
        let saved = ((try? await history.versions(of: path)) ?? [])
        var commits: [GitCommit] = []
        var uncommitted = false
        if let reader {
            commits = (try? await reader.history(of: path, limit: 100)) ?? []
            if !commits.isEmpty {
                let state = try? await GitHeadComparison.compare(
                    reader: reader, path: path, current: currentText, normalize: NoteText.withLineFeeds)
                if case .differs? = state { uncommitted = true }
            }
        }
        entries[.app] = saved.map { version in
            HistoryEntry(
                id: "app:" + version.id, origin: .saved(version),
                title: version.time.formatted(date: .abbreviated, time: .shortened), detail: version.device,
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
            appVersions: saved.count, gitCommits: commits.count, repositoryAvailable: reader != nil)
        source = NoteHistorySource.preferred(from: sources)
    }

    private func compare() {
        compareTask?.cancel()
        versionText = nil
        guard let selection, let entry = shownEntries.first(where: { $0.id == selection }) else {
            comparison = .none
            return
        }
        comparison = .loading
        let path = path
        let current = currentText
        let reader = git?.repositoryReader
        let vaultID = vaultID
        let support = applicationSupport
        compareTask = Task {
            let loaded = await Self.text(of: entry, path: path, reader: reader, vaultID: vaultID, support: support)
            guard !Task.isCancelled else { return }
            switch loaded {
            case .text(let old):
                versionText = old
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

    private static func text(
        of entry: HistoryEntry, path: String, reader: (any GitStateReading)?, vaultID: UUID, support: URL
    ) async -> GitVersionText {
        switch entry.origin {
        case .uncommitted:
            guard let reader else { return .missing }
            guard let data = try? await reader.contents(of: path, at: .head, maxBytes: 2_000_000) else {
                return .missing
            }
            return String(data: data, encoding: .utf8).map { .text($0) } ?? .notText
        case .commit(let hash):
            guard let reader else { return .missing }
            return (try? await GitVersionText.load(reader: reader, path: path, commit: hash)) ?? .missing
        case .saved(let version):
            let history = StoredVersionHistory(
                storage: FileVersionHistoryStorage(
                    directory: VaultSupportFolders.history(applicationSupport: support, vaultID: vaultID)),
                deviceName: "")
            guard version.size <= Int64(HistoryDiff.maxBytes) else { return .tooLarge }
            guard let data = try? await history.data(for: version) else { return .missing }
            return String(data: data, encoding: .utf8).map { .text($0) } ?? .notText
        }
    }
}
