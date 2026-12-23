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

    /// Decides what the drop of `items` onto `folder` (`""` is the vault) does.
    public func dropPlan(_ items: [DraggedItem], into folder: String) -> DropPlan {
        guard let first = items.first, first.vault == vault.id else { return .nothing }
        let selection = TreeSelection.topLevel(first.selection.filter { root.item(at: $0) != nil })
        if selection.count > 1, selection.contains(first.path) { return .several(selection) }
        guard let model = moveModel(for: first.path, into: folder) else { return .nothing }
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

    /// Whether the pin action of a selection pins (`true`) or unpins (all are pinned already).
    public func pinsSelection(_ paths: [String]) -> Bool {
        !paths.allSatisfy(isPinned)
    }

    public func setPinned(_ paths: [String], _ pinned: Bool) {
        for path in paths where root.item(at: path) != nil { setPinned(path, pinned) }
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

    /// Takes back the last move to the trash, rename or move. Returns why it could not (a note was changed meanwhile);
    /// nothing is done then.
    public func undoLatest() async -> String? {
        guard canUndoLatest, let undo = latestUndo else { return nil }
        switch undo {
        case .trash:
            let before = lastTrashed
            do { try await restoreLastTrashed() } catch {
                // Items of a selection that did not come back stay on offer; the offer of a single one goes.
                if lastTrashed == before { dismissLastTrashed() }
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
