import Foundation
import VaultKit

// What the window shows when no tab is left (docs/09). A tab never stays empty and the window never shows an
// empty state: when the last tab is closed (or its note is deleted), ``emptyWindowTarget()`` decides what is opened
// instead. It is the one place for that rule.

/// What a window without a tab opens.
enum EmptyWindowTarget: Equatable {
    /// The note that was changed last.
    case note(String)
    /// A new note: the vault has no note that can be opened.
    case newNote
}

extension VaultSession {
    /// The rule: the note of the vault that was changed last (a locked note is not opened without a request for
    /// it), a new note in an empty vault.
    func emptyWindowTarget() async -> EmptyWindowTarget {
        var candidates: [String] = []
        func collect(_ item: TreeItem) {
            for child in item.children {
                if child.isFolder {
                    collect(child)
                } else if child.kind == .note && !child.isLocked {
                    candidates.append(child.id)
                }
            }
        }
        collect(root)
        guard !candidates.isEmpty else { return .newNote }
        let dates = await modifiedDates(of: candidates)
        // A note that is gone from the disk (it was deleted just now, the tree is not read again yet) is no target.
        let dated = candidates.compactMap { path in dates[path].map { (path: path, date: $0) } }
        guard let newest = dated.max(by: { $0.date < $1.date }) else { return .newNote }
        return .note(newest.path)
    }

    /// Opens ``emptyWindowTarget()`` in a tab, unless a tab was opened meanwhile.
    func openEmptyWindowTarget() async {
        let target = await emptyWindowTarget()
        guard !isStopped, !Task.isCancelled, tabs.isEmpty else { return }
        switch target {
        case .note(let path):
            open(path)
        case .newNote:
            await createNote(named: String(localized: "Untitled"), in: "")
        }
    }

    /// Starts ``openEmptyWindowTarget()``; `emptyWindowTask` lets a test wait for it.
    func openEmptyWindowTargetSoon() {
        emptyWindowTask?.cancel()
        emptyWindowTask = Task { [weak self] in await self?.openEmptyWindowTarget() }
    }
}
