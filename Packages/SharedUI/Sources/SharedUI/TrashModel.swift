import Foundation
import Observation
import SyncKit
import VaultKit

/// One file in the trash of the vault, as the browser lists it. Only names and times: what lies in the file is
/// never read (a locked note stays encrypted bytes).
public struct TrashRow: Identifiable, Equatable, Sendable {
    public var id: String { item.trashPath }
    public let item: TrashItem
    /// The file name without `.md` (and without `.n62lock` of a locked note).
    public let name: String
    /// The folder the file came from; empty for the root of the vault.
    public let folder: String
    public let isLocked: Bool
    /// Only a regular file can be taken back; a link or another kind of item can only be deleted.
    public var canRestore: Bool { item.isFile }
    /// Whole days until the trash empties itself; 0 on the last day.
    public let daysLeft: Int

    init(item: TrashItem, retentionDays: Int, now: Date) {
        self.item = item
        let fileName = VaultPath.name(of: item.originalPath)
        isLocked = fileName.hasSuffix(".n62lock")
        let visible = isLocked ? String(fileName.dropLast(".n62lock".count)) : fileName
        name = visible.hasSuffix(".md") ? String(visible.dropLast(3)) : visible
        folder = VaultPath.parent(of: item.originalPath)
        let age = max(0, now.timeIntervalSince(item.trashedAt))
        daysLeft = max(0, retentionDays - Int(age / 86400))
    }
}

/// What the user has to confirm before something is deleted for good.
public enum TrashConfirmation: Equatable, Sendable {
    case delete(TrashRow)
    /// Exactly the rows the question was asked about: what came into the trash since is not deleted.
    case emptyAll(rows: [TrashRow])
}

/// Why the trash could not be read or changed.
public enum TrashFailure: Error, Equatable, Sendable {
    case unreadable(String)
    case failed(String)
}

/// The trash browser (docs/09, "Koš"): the list of what lies in `.trash/` with Restore, Delete Permanently and
/// Empty Trash. Deleting for good never happens without a confirmation: ``requestDelete(_:)`` and
/// ``requestEmptyAll()`` only ask, and ``confirm()`` does it. All work on the disk runs off the main thread.
@MainActor
@Observable
public final class TrashModel: Identifiable {
    public enum Phase: Equatable, Sendable {
        case loading
        case loaded
        case failed(TrashFailure)
    }

    public private(set) var phase = Phase.loading
    public private(set) var rows: [TrashRow] = []
    /// What waits for a yes or a no; the view shows the question.
    public private(set) var confirmation: TrashConfirmation?
    /// The failure of the last action (the list stays); the view shows it and calls ``dismissFailure()``.
    public private(set) var actionFailure: TrashFailure?
    /// True while an action runs; the buttons are off then.
    public private(set) var isBusy = false

    @ObservationIgnored private let trash: VaultTrash
    @ObservationIgnored private let now: @MainActor () -> Date
    /// Tells the window that the vault changed: the vault paths that came back (a restored file is in the tree
    /// again) and the trash paths that were restored or deleted.
    @ObservationIgnored private let didChange: @MainActor (_ restored: [String], _ gone: [String]) async -> Void

    init(
        vault: Vault, now: @escaping @MainActor () -> Date,
        didChange: @escaping @MainActor (_ restored: [String], _ gone: [String]) async -> Void
    ) {
        trash = VaultTrash(vault: vault)
        self.now = now
        self.didChange = didChange
    }

    public var retentionDays: Int { trash.retentionDays }

    /// Reads the trash again.
    public func load() async {
        let trash = trash
        do {
            let moment = now()
            let items = try await OffMain.job { try trash.items(now: moment) }.value
            rows = items.map { TrashRow(item: $0, retentionDays: trash.retentionDays, now: moment) }
            phase = .loaded
        } catch {
            rows = []
            phase = .failed(.unreadable((error as NSError).localizedDescription))
        }
    }

    /// Takes the file back to where it was; when something is there now it comes back as `name (obnoveno).md`.
    /// Nothing is replaced. Returns the path it has now.
    @discardableResult
    public func restore(_ row: TrashRow) async -> String? {
        guard !isBusy else { return nil }
        isBusy = true
        defer { isBusy = false }
        let trash = trash
        let item = row.item
        do {
            let path = try await OffMain.job { try trash.restore(item) }.value
            await load()
            await didChange([path], [item.trashPath])
            return path
        } catch {
            await fail(error)
            return nil
        }
    }

    /// Asks whether the file should be deleted for good; nothing is deleted yet.
    public func requestDelete(_ row: TrashRow) {
        guard !isBusy else { return }
        confirmation = .delete(row)
    }

    /// Asks whether the whole trash should be emptied; nothing is deleted yet.
    public func requestEmptyAll() {
        guard !isBusy, !rows.isEmpty else { return }
        confirmation = .emptyAll(rows: rows)
    }

    /// The question was answered with no.
    public func cancel() { confirmation = nil }

    /// The question was answered with yes: deletes what was asked for. The caller passes the question it got from
    /// the dialog (`presenting:`), not whatever ``confirmation`` is by then: closing the dialog answers it with
    /// ``cancel()`` before the button's action runs. Only what is in `asked` is deleted, and only the items that
    /// are still the listed ones.
    public func confirm(_ asked: TrashConfirmation) async {
        guard !isBusy else { return }
        confirmation = nil
        isBusy = true
        defer { isBusy = false }
        let trash = trash
        let doomed: [TrashItem]
        switch asked {
        case .delete(let row): doomed = [row.item]
        case .emptyAll(let rows): doomed = rows.map(\.item)
        }
        do {
            _ = try await OffMain.job { try trash.emptyAll(doomed) }.value
            await load()
            await didChange([], doomed.map(\.trashPath))
        } catch {
            await fail(error, gone: doomed.map(\.trashPath))
        }
    }

    public func dismissFailure() { actionFailure = nil }

    /// The list is read again (what the action did is on the disk), then the failure is shown.
    private func fail(_ error: Error, gone: [String] = []) async {
        await load()
        await didChange([], gone)
        actionFailure = .failed((error as NSError).localizedDescription)
    }
}
