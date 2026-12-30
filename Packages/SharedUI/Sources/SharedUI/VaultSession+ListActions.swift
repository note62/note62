import CoreTransferable
import Foundation
import UniformTypeIdentifiers
import VaultKit

// What the lists of iPhone and iPad (and the tree of the Mac) do with more notes at once, with a dragged item and with
// the undo (docs/09, "Soubory" and "iPad").

/// An item of a list dragged to another folder. `selection` is the whole selection when the dragged item is part of
/// one, which then moves along.
public struct DraggedItem: Codable, Transferable, Sendable {
    /// The vault the path belongs to: a window of another vault does not take the item.
    public let vault: UUID
    public let path: String
    public var selection: [String]

    public init(vault: UUID, path: String, selection: [String] = []) {
        self.vault = vault
        self.path = path
        self.selection = selection
    }

    public static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .json)
    }
}

/// What a drop of items onto a folder does.
public enum DropPlan {
    /// Nothing to move: the items are there already, or a folder would go into itself.
    case nothing
    /// One item: the dialog shows what changes.
    case single(RefactorModel)
    /// A selection: moved at once, ⌘Z takes it back.
    case several([String])
}

extension VaultSession {
    // MARK: - Drop

    /// Decides what the drop of `items` onto `folder` (`""` is the vault) does. A drag may carry more items, each
    /// alone or with its selection: all of them move.
    public func dropPlan(_ items: [DraggedItem], into folder: String) -> DropPlan {
        let dragged = items.filter { $0.vault == vault.id }.flatMap { item in
            item.selection.contains(item.path) ? item.selection : [item.path]
        }
        let paths = TreeSelection.topLevel(Set(dragged).filter { root.item(at: $0) != nil })
        if paths.count > 1 { return .several(paths) }
        guard let path = paths.first, let model = moveModel(for: path, into: folder) else { return .nothing }
        return .single(model)
    }

    /// The same for the tree of the Mac, where an item of the selection takes the whole selection of the tree along.
    public func treeDropPlan(_ items: [DraggedItem], into folder: String) -> DropPlan {
        let paths = items.filter { $0.vault == vault.id }.map(\.path)
        if let targets = dragTargets(for: paths) { return .several(targets) }
        guard let path = paths.first, let model = moveModel(for: path, into: folder) else { return .nothing }
        return .single(model)
    }

    // MARK: - Archive and pin

    /// Moves the items into the folder of the role Archive, as ``moveItems(_:into:)``. What cannot go (a locked note)
    /// is reported; what is in the archive already is left alone. Without such a folder nothing is done (`nil`).
    public func archiveItems(_ paths: [String]) async -> BulkOutcome? {
        guard let folder = archiveFolder else { return nil }
        var movable: [String] = []
        var unchanged: [String] = []
        var refused: [BulkFailure] = []
        for path in TreeSelection.topLevel(paths.filter { root.item(at: $0) != nil }) {
            switch archiveOffer(for: path) {
            case .available: movable.append(path)
            case .hidden where root.item(at: path)?.kind == .attachment && !VaultPath.isDescendant(path, of: folder):
                // A diagram, a data file or an attachment has no archive action of its own.
                let name = root.item(at: path)?.displayName ?? VaultPath.name(of: path)
                let why = String(localized: "Only notes and folders can be moved to the archive.")
                refused.append(BulkFailure(path: path, name: name, reason: .refactor(.other(why))))
            case .hidden: unchanged.append(path)
            case .unavailable(let block):
                let name = root.item(at: path)?.displayName ?? VaultPath.name(of: path)
                let reason: BulkFailureReason =
                    switch block {
                    case .locked: .refactor(.lockedNote)
                    case .busy(let error): .item(error)
                    case .noFolder, .hasRole: .refactor(.other(block.message ?? ""))
                    }
                refused.append(BulkFailure(path: path, name: name, reason: reason))
            }
        }
        var outcome = await moveItems(movable, into: folder)
        outcome.unchanged += unchanged
        outcome.failures += refused
        return outcome
    }

    // MARK: - Undo

    /// Whether ⌘Z (and the undo of the system) outside the text has something to take back. A rename or a move waits
    /// while the open note has text that is not written yet, as on the Mac.
    public var canUndoLatest: Bool {
        switch latestUndo {
        case .trash: true
        case .refactor: openNote?.isDirty != true
        case nil: false
        }
    }

    /// After a restore of the trash that failed: the offer of a single item goes. A selection of several stays on
    /// offer, also when none of its items came back, so that it can be tried again.
    public func giveUpFailedUndo(of before: TrashedItem?) {
        guard let before, before.itemCount == 1, lastTrashed == before else { return }
        dismissLastTrashed()
    }

    /// Takes back the last move to the trash, rename or move. Returns why it could not (a note was changed meanwhile);
    /// nothing is done then.
    public func undoLatest() async -> String? {
        guard canUndoLatest, let undo = latestUndo else { return nil }
        switch undo {
        case .trash:
            let before = lastTrashed
            do { try await restoreLastTrashed() } catch {
                giveUpFailedUndo(of: before)
                return ItemText.message((error as? ItemError) ?? .other(error.localizedDescription))
            }
        case .refactor:
            do { try await undoLastRefactor() } catch {
                return RefactorText.message((error as? RefactorError) ?? .other(error.localizedDescription))
            }
        }
        return nil
    }
}

extension VaultSession {
    /// Collapses every folder of the tree.
    public func collapseAll() {
        guard !expanded.isEmpty else { return }
        expanded = []
        rebuildRows()
        persistWorkspace()
    }
}
