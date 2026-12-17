import Foundation
import VaultKit

// The selection of several items in the tree and the actions on it: a move, the trash, the favorites (docs/09,
// "Soubory"). The window only draws; which items an action works on, what failed and how it is taken back is decided
// here.

/// Why one item of a selection could not be moved or trashed.
public enum BulkFailureReason: Equatable, Sendable {
    case item(ItemError)
    case refactor(RefactorError)
}

/// An item that an action on a selection could not handle; the others were handled all the same.
public struct BulkFailure: Equatable, Sendable {
    public let path: String
    /// The name as the tree shows it.
    public let name: String
    public let reason: BulkFailureReason

    /// The item could not be handled because it is, or holds, a locked note and the session is locked: unlocking helps.
    public var needsUnlock: Bool { reason == .item(.lockedNote) || reason == .refactor(.lockedNote) }
}

/// What an action on a selection did.
public struct BulkOutcome: Equatable, Sendable {
    /// The items that were moved or trashed (their paths before the action).
    public internal(set) var done: [String] = []
    /// The items that were already where they were asked to go.
    public internal(set) var unchanged: [String] = []
    public internal(set) var failures: [BulkFailure] = []
    /// The links that were rewritten by a move, and the notes they are in.
    public internal(set) var rewrittenLinks = 0
    public internal(set) var changedNotes = 0

    public var isEmpty: Bool { done.isEmpty && unchanged.isEmpty && failures.isEmpty }
}

/// What a move of a selection to the trash needs the window to ask or tell before it starts.
public struct BulkTrashPlan: Equatable, Sendable {
    /// Every item that was asked for (a folder and something inside it count as the folder), those that cannot go
    /// included: they are handed to ``VaultSession/moveItemsToTrash(_:)`` too, so that they are reported and stay
    /// selected.
    public let paths: [String]
    /// The items that go.
    public let targets: [String]
    /// The items that cannot go: they are reported, the others still go.
    public let refused: [BulkFailure]
    public let folders: Int
    /// The notes and the other files that the folders take along, at any depth, and the items that are not folders.
    public let notes: Int
    public let attachments: Int

    /// A folder takes its notes along, so the user is asked first (as for one folder).
    public var needsConfirmation: Bool { folders > 0 && !targets.isEmpty }
}

extension VaultSession {
    // MARK: - Selection

    /// The selection as it is now. `selection` is the item the keyboard works from; when something else set it (a
    /// link, the daily note) the selected items are that one alone.
    var treeSelection: TreeSelection {
        let state = items.treeSelection
        return state.cursor == selection ? state : TreeSelection(single: selection)
    }

    /// Changes the selection and keeps the item of the keyboard (`selection`) with it. Does not open anything.
    func changeSelection(_ change: (inout TreeSelection) -> Void) {
        var state = treeSelection
        change(&state)
        items.treeSelection = state
    }

    private var visibleIDs: [String] { rows.map(\.id) }

    /// The selected items that exist, in the order of the rows (those inside a collapsed folder follow).
    public var selectedPaths: [String] {
        let wanted = treeSelection.paths.filter { root.item(at: $0) != nil }
        return Self.orderedPaths(wanted, visible: visibleIDs)
    }

    private static func orderedPaths(_ wanted: Set<String>, visible: [String]) -> [String] {
        let shown = visible.filter(wanted.contains)
        let hidden = wanted.subtracting(shown).sorted()
        return shown + hidden
    }

    public func isSelected(_ path: String) -> Bool {
        treeSelection.contains(path)
    }

    /// More than one item is selected.
    public var hasMultipleSelection: Bool { selectedPaths.count > 1 }

    /// The items an action on the selection works on: a folder and something inside it count as the folder alone.
    public var selectionTargets: [String] {
        TreeSelection.topLevel(selectedPaths, ordered: visibleIDs)
    }

    /// The items a drag moves: dragging an item of a selection of several takes the whole selection along (a folder
    /// and something inside it count as the folder, so there may be just one target); `nil` when the dragged items
    /// are not part of such a selection and move on their own.
    public func dragTargets(for dragged: [String]) -> [String]? {
        guard hasMultipleSelection, dragged.contains(where: isSelected) else { return nil }
        let targets = selectionTargets
        return targets.isEmpty ? nil : targets
    }

    /// ⌘-click: the item joins the selection or leaves it. Nothing is opened.
    public func toggleSelection(_ path: String) {
        guard root.item(at: path) != nil else { return }
        changeSelection { $0.toggle(path) }
        selection = items.treeSelection.cursor
    }

    /// ⇧-click: the range from the item chosen last to this one, in the order of the rows. Nothing is opened.
    public func extendSelection(to path: String) {
        guard root.item(at: path) != nil else { return }
        let visible = visibleIDs
        changeSelection { $0.extend(to: path, visible: visible) }
        selection = items.treeSelection.cursor
    }

    /// ⇧ with an arrow: the range grows or shrinks by one row. Nothing is opened.
    public func extendSelection(by step: Int) {
        let visible = visibleIDs
        guard !visible.isEmpty else { return }
        changeSelection { $0.extend(by: step, visible: visible) }
        selection = items.treeSelection.cursor
    }

    /// Esc: nothing is selected. What is open stays open.
    public func clearSelection() {
        items.treeSelection = TreeSelection()
        selection = nil
    }

    /// The items stay selected, those that could not be handled by an action on the selection.
    func keepSelected(_ paths: [String]) {
        let existing = paths.filter { root.item(at: $0) != nil }
        guard !existing.isEmpty else { return }
        items.treeSelection = TreeSelection(paths: Set(existing), cursor: existing.last)
        selection = existing.last
    }

    // MARK: - Move

    /// Moves the items into `folder` (`""` is the vault), each with its links fixed as a move of one item. An item
    /// that cannot go (a locked note, a name taken in the folder, a disk error) is reported and the others still go;
    /// ⌘Z takes the whole move back in one step. There is no preview of the links: the undo is the way back.
    @discardableResult
    public func moveItems(_ paths: [String], into folder: String) async -> BulkOutcome {
        var pending = TreeSelection.topLevel(paths.filter { root.item(at: $0) != nil }, ordered: visibleIDs).map {
            (original: $0, current: $0)
        }
        var outcome = BulkOutcome()
        var outcomes: [RefactorOutcome] = []
        var undoable = true
        // Where the items that were already handled in this step are now (moved, already in the folder or failed):
        // they are chosen by the user, so no note takes them along into `attachments/` (whatever the order).
        var placed: [String] = []
        while !pending.isEmpty {
            let (original, path) = pending.removeFirst()
            let name = root.item(at: path)?.displayName ?? VaultPath.name(of: path)
            if VaultPath.normalized(VaultPath.parent(of: path)) == VaultPath.normalized(folder) {
                outcome.unchanged.append(original)
                placed.append(path)
                continue
            }
            do {
                let keeping = Set(pending.map(\.current) + placed)
                let preview = try await planRefactor(.move(path: path, folder: folder), keepingInPlace: keeping)
                let result = try await applyRefactor(preview)
                outcomes.append(result)
                if lastRefactor == nil { undoable = false }
                outcome.done.append(original)
                outcome.rewrittenLinks += result.rewrittenLinkCount
                outcome.changedNotes += result.changedNoteCount
                // A note takes the attachments only it uses along (`LinkRefactor`): the items that are still to go
                // are followed to where they are now, and an attachment that was chosen too then goes to the
                // folder the user chose.
                let moves = result.receipt.moves.map { (from: $0.from, to: $0.to) }
                pending = pending.map { ($0.original, Self.moved($0.current, by: moves)) }
                placed = placed.map { Self.moved($0, by: moves) } + [result.destination]
            } catch {
                let reason = (error as? RefactorError) ?? .other((error as NSError).localizedDescription)
                outcome.failures.append(BulkFailure(path: path, name: name, reason: .refactor(reason)))
                placed.append(path)
            }
        }
        // One step for ⌘Z. A note that was locked on arrival has no undo (as for one item): then there is none.
        if let last = outcomes.last, undoable {
            earlierRefactors = Array(outcomes.dropLast())
            lastRefactor = last
        } else if !outcomes.isEmpty {
            earlierRefactors = []
            lastRefactor = nil
        }
        keepSelected(outcome.failures.map(\.path))
        return outcome
    }

    /// The folders a selection can be moved into: every folder except those inside an item that moves (a folder
    /// cannot go into itself).
    public func folders(forMovingAway paths: [String]) -> [String] {
        let targets = TreeSelection.topLevel(paths)
        return allFolders.filter { folder in !targets.contains { VaultPath.isDescendant(folder, of: $0) } }
    }

    /// The dialog of a move of the selected items whose folder the user chooses.
    public func bulkMoveModel(for paths: [String]) -> BulkMoveModel? {
        let targets = TreeSelection.topLevel(paths.filter { root.item(at: $0) != nil }, ordered: visibleIDs)
        guard targets.count > 1 else { return nil }
        return BulkMoveModel(session: self, paths: targets)
    }

    // MARK: - Trash

    /// Decides before anything is asked or moved which of the items go to the trash, and what the question for the
    /// folders among them says.
    public func bulkTrashPlan(for paths: [String]) -> BulkTrashPlan {
        let candidates = TreeSelection.topLevel(paths.filter { root.item(at: $0) != nil }, ordered: visibleIDs)
        var targets: [String] = []
        var refused: [BulkFailure] = []
        var folders = 0
        var notes = 0
        var attachments = 0
        for path in candidates {
            guard let item = root.item(at: path) else { continue }
            do { try refuseLocked(path) } catch {
                refused.append(
                    BulkFailure(
                        path: path, name: item.displayName, reason: .item((error as? ItemError) ?? .lockedNote)))
                continue
            }
            targets.append(path)
            if item.isFolder {
                folders += 1
                notes += noteCount(in: path)
                attachments += attachmentCount(in: path)
            } else if item.kind == .note {
                notes += 1
            } else {
                attachments += 1
            }
        }
        return BulkTrashPlan(
            paths: candidates, targets: targets, refused: refused, folders: folders, notes: notes,
            attachments: attachments)
    }

    /// Moves the items to the trash of the vault. An item that cannot go (a locked note, unsaved text that could not
    /// be written, a disk error) is reported and the others still go; ⌘Z (or the button of the bar) takes them all
    /// back in one step.
    @discardableResult
    public func moveItemsToTrash(_ paths: [String]) async -> BulkOutcome {
        let candidates = TreeSelection.topLevel(paths.filter { root.item(at: $0) != nil }, ordered: visibleIDs)
        var outcome = BulkOutcome()
        var trashed: [TrashedItem] = []
        for path in candidates {
            let name = root.item(at: path)?.displayName ?? VaultPath.name(of: path)
            do {
                trashed.append(try await trashItem(path))
                outcome.done.append(path)
            } catch {
                let reason = (error as? ItemError) ?? .other((error as NSError).localizedDescription)
                outcome.failures.append(BulkFailure(path: path, name: name, reason: .item(reason)))
            }
        }
        // An item may carry others of its own (the protected attachments of a locked note): one flat list for the undo.
        let flat = trashed.flatMap { item -> [TrashedItem] in
            var alone = item
            alone.others = []
            return [alone] + item.others
        }
        if var first = flat.first {
            first.others = Array(flat.dropFirst())
            offerUndo(of: first)
            recordPathChange(removed: outcome.done)
            persistWorkspace()
        }
        keepSelected(outcome.failures.map(\.path))
        return outcome
    }

    // MARK: - Favorites

    /// What the favorites action of a selection does: notes and files of diagrams can be favorites (folders and
    /// attachments cannot), and it adds them unless they all are favorites already.
    public enum FavoriteChange: Equatable, Sendable {
        case add
        case remove
    }

    /// The change of the favorites for the selected items; `nil` when none of them can be a favorite.
    public func favoriteChange(for paths: [String]) -> FavoriteChange? {
        let eligible = TreeSelection.topLevel(paths).filter(canFavorite)
        guard !eligible.isEmpty else { return nil }
        return eligible.allSatisfy(isFavorite) ? .remove : .add
    }

    /// Adds the items that can be favorites to the favorites, or takes them out.
    public func setFavorite(_ paths: [String], _ favorite: Bool) {
        for path in TreeSelection.topLevel(paths, ordered: visibleIDs) where canFavorite(path) {
            setFavorite(path, favorite)
        }
    }
}
