import Foundation
import Observation
import VaultKit

// Where the items dragged over the tree of the vault will land (docs/09, "Dragging over the tree", #1548). One rule for
// the Mac, the iPhone and the iPad; the views are in `TreeDropMarkViews.swift`.

/// What is under the pointer or the finger: a row of the tree, or the space that is the vault itself.
public enum TreeDropPlace: Hashable, Sendable {
    case row(String)
    case space
}

/// What is dragged over the tree.
public enum TreeDropCargo: Hashable, Sendable {
    /// Items of a tree or a list of the app.
    case items
    /// Files from outside of the app, which are copied.
    case files
}

/// What the tree marks while something is dragged over it.
public enum TreeDropMark: Equatable, Sendable {
    /// The row of the folder that is under the pointer.
    case folder(String)
    /// The folder of the file that is under the pointer, with its visible content.
    case contents(of: String)
    /// The whole tree: the items go to the root of the vault.
    case tree
}

/// The item of the app that is being dragged. The system does not tell the content of a drag before the drop, so the
/// item is remembered when its drag starts. The next drag replaces it; there is no need to know how a drag ended.
@MainActor
public final class RunningTreeDrag {
    public static let shared = RunningTreeDrag()
    public private(set) var item: DraggedItem?

    /// Call where the system asks for the content of a drag, which is when it starts.
    public func start(_ item: DraggedItem) -> DraggedItem {
        self.item = item
        return item
    }
}

extension VaultSession {
    /// The folder a drop at `place` goes to (`""` is the vault): a folder takes it itself, a file stands for the folder
    /// it is in.
    public func dropFolder(at place: TreeDropPlace) -> String {
        guard case .row(let path) = place else { return "" }
        return root.item(at: path)?.isFolder == true ? path : VaultPath.parent(of: path)
    }

    /// The mark of a drag at `place`; `nil` when the drop would do nothing. `item` is the dragged item of the app,
    /// `nil` for files from outside.
    func dropMark(at place: TreeDropPlace, dragging item: DraggedItem?) -> TreeDropMark? {
        let folder = dropFolder(at: place)
        if let item, !wouldMove(item, into: folder) { return nil }
        if folder.isEmpty { return .tree }
        return place == .row(folder) ? .folder(folder) : .contents(of: folder)
    }

    /// Whether a closed folder may open under the drag: not one that is dragged itself or lies in a dragged folder.
    func mayOpen(_ folder: String, dragging item: DraggedItem?) -> Bool {
        guard let item else { return true }
        let dragged = draggedPaths(item)
        return !dragged.isEmpty && !dragged.contains { VaultPath.isDescendant(folder, of: $0) }
    }

    /// The item, or the selection it takes along (see ``dragTargets(for:)`` and ``dropPlan(_:into:)``). Nothing for an
    /// item of another vault.
    private func draggedPaths(_ item: DraggedItem) -> Set<String> {
        guard item.vault == vault.id else { return [] }
        if item.selection.contains(item.path) { return Set(item.selection) }
        return hasMultipleSelection && isSelected(item.path) ? Set(selectedPaths) : Set([item.path])
    }

    /// Whether at least one of the dragged items would move. What lies in a dragged folder goes with the folder. The
    /// paths decide first and the first item that moves is enough, so a selection of thousands is no matter.
    private func wouldMove(_ item: DraggedItem, into folder: String) -> Bool {
        let dragged = draggedPaths(item)
        return dragged.contains { path in
            var above = VaultPath.parent(of: path)
            while !above.isEmpty {
                if dragged.contains(above) { return false }
                above = VaultPath.parent(of: above)
            }
            return canMove(path, into: folder)
        }
    }
}

/// The state of a drag over one tree. Only the views of the mark read it, so a drag does not draw the tree again.
@MainActor
@Observable
public final class TreeDropModel {
    public private(set) var mark: TreeDropMark?
    /// The last visible row of the marked content, which closes the border.
    private(set) var lastRow: String?

    private struct Hover: Equatable {
        let place: TreeDropPlace
        let cargo: TreeDropCargo
    }

    /// A row and the space around it report on their own, in any order; the row counts.
    @ObservationIgnored private var row: Hover?
    @ObservationIgnored private var space: Hover?
    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private let drag: RunningTreeDrag
    @ObservationIgnored private let wait: (@Sendable () async throws -> Void)?

    /// - Parameter opensFolders: a closed folder opens when the drag stays over it for a moment (the Mac).
    public convenience init(opensFolders: Bool) {
        let moment: @Sendable () async throws -> Void = { try await Task.sleep(for: .milliseconds(700)) }
        self.init(drag: .shared, wait: opensFolders ? moment : nil)
    }

    /// - Parameter wait: how long the drag stays over a closed folder before it opens; `nil` when folders do not open.
    init(drag: RunningTreeDrag, wait: (@Sendable () async throws -> Void)?) {
        self.drag = drag
        self.wait = wait
    }

    /// The drag came over `place` or left it.
    public func hover(_ place: TreeDropPlace, _ cargo: TreeDropCargo, isOver: Bool, in session: VaultSession) {
        let before = row ?? space
        let hover = Hover(place: place, cargo: cargo)
        if place == .space {
            if isOver { space = hover } else if space == hover { space = nil }
        } else {
            if isOver { row = hover } else if row == hover { row = nil }
        }
        guard (row ?? space) != before else { return }
        refresh(in: session)
        openLater(in: session)
    }

    /// The row went off the screen (the tree scrolled under the drag), so it does not say any more that the drag left.
    public func rowDisappeared(_ path: String, in session: VaultSession) {
        guard row?.place == .row(path) else { return }
        row = nil
        opening?.cancel()
        refresh(in: session)
    }

    /// The items were dropped.
    public func end() {
        row = nil
        space = nil
        opening?.cancel()
        set(nil, lastRow: nil)
    }

    /// Works the mark out again, also after the rows changed under the drag.
    func refresh(in session: VaultSession) {
        guard let hover = row ?? space else { return set(nil, lastRow: nil) }
        // Items of the app whose start was not seen (an older window of another copy of the app) are not known.
        let item = hover.cargo == .items ? drag.item : nil
        guard hover.cargo == .files || item != nil, let mark = session.dropMark(at: hover.place, dragging: item) else {
            return set(nil, lastRow: nil)
        }
        guard case .contents(let folder) = mark else { return set(mark, lastRow: nil) }
        guard let start = session.rows.firstIndex(where: { $0.id == folder }) else { return set(nil, lastRow: nil) }
        let depth = session.rows[start].depth
        let content = session.rows[(start + 1)...].prefix { $0.depth > depth }
        set(mark, lastRow: content.last?.id ?? folder)
    }

    private func set(_ mark: TreeDropMark?, lastRow: String?) {
        if self.mark != mark { self.mark = mark }
        if self.lastRow != lastRow { self.lastRow = lastRow }
    }

    // MARK: - Opening a folder

    private func openLater(in session: VaultSession) {
        opening?.cancel()
        opening = nil
        guard let wait, let hover = row, case .row(let path) = hover.place,
            let shown = session.rows.first(where: { $0.id == path }), shown.isExpandable, !shown.isExpanded,
            session.mayOpen(path, dragging: hover.cargo == .items ? drag.item : nil)
        else { return }
        opening = Task { [weak self, weak session] in
            do { try await wait() } catch { return }
            guard !Task.isCancelled, let self, let session, self.row == hover, !session.isExpanded(path) else { return }
            session.setExpanded(path, true)
            self.refresh(in: session)
        }
    }

    // MARK: - The part of a row

    /// The part of the marked area that a row draws: the first one has the top of the border, the last one the bottom.
    struct RowPart: Equatable {
        var isTop: Bool
        var isBottom: Bool
    }

    func part(ofRow path: String) -> RowPart? {
        switch mark {
        case .folder(let folder): path == folder ? RowPart(isTop: true, isBottom: true) : nil
        case .contents(let folder):
            VaultPath.isDescendant(path, of: folder)
                ? RowPart(isTop: path == folder, isBottom: path == lastRow) : nil
        case .tree, nil: nil
        }
    }

    /// The part of what the tree shows between an open folder and its content.
    func part(below path: String) -> RowPart? {
        guard case .contents = mark, let part = part(ofRow: path), !part.isBottom else { return nil }
        return RowPart(isTop: false, isBottom: false)
    }
}
