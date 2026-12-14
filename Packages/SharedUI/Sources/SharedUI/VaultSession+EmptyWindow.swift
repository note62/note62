import Foundation
import VaultKit

// What the window shows when no tab is left (docs/09). A tab never stays empty and the window never shows an
// empty state: when the last tab is closed (or its note is deleted), ``emptyWindowTarget()`` decides what is opened
// instead. It is the one place for that rule. The home page of the vault (docs/09) comes first; without one, or when
// it cannot be opened, the note changed last is opened.

/// What a window without a tab opens.
enum EmptyWindowTarget: Equatable {
    /// The note that was changed last.
    case note(String)
    /// The daily note of today (the home page): it is created when it does not exist yet.
    case dailyNote
    /// A new note: the vault has no note that can be opened.
    case newNote
}

extension VaultSession {
    /// The rule: the home page when the vault has one that can be opened, else the note of the vault that was changed
    /// last (a locked note is not opened without a request for it), a new note in an empty vault.
    func emptyWindowTarget() async -> EmptyWindowTarget {
        refreshHomePage()
        switch homePage {
        case .note(let path):
            if let note = homeNotePath(path) { return .note(note) }
        case .dailyNote:
            if dailyNotesEnabled { return .dailyNote }
        case .none:
            break
        }
        return await lastChangedTarget()
    }

    /// The note changed last, or a new note when the vault has none.
    private func lastChangedTarget() async -> EmptyWindowTarget {
        var candidates: [String] = []
        func collect(_ item: TreeItem) {
            for child in item.children {
                if child.isFolder {
                    collect(child)
                } else if child.kind == .note && !child.isLocked && !isHeldByMove(child.id) {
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

    #if os(macOS)
    static let platformFillsEmptyWindow = true
    #else
    static let platformFillsEmptyWindow = false
    #endif

    /// Opens ``emptyWindowTarget()`` in a tab, unless a tab was opened meanwhile (also while the new note of an
    /// empty vault was being written: it is then only created, not opened over what the person chose).
    func openEmptyWindowTarget() async {
        var target = await emptyWindowTarget()
        guard !isStopped, !Task.isCancelled, tabs.isEmpty else { return }
        if target == .dailyNote {
            // The daily note is made when it is missing; when that fails the note changed last is opened.
            let path = await openDailyNote(reveal: false)
            guard !isStopped, !Task.isCancelled, tabs.isEmpty else { return }
            // A daily note being moved to the trash cannot be opened: the note changed last takes its place.
            if let path, !isLockedPath(path), !isHeldByMove(path) {
                open(path)
                return
            }
            target = await lastChangedTarget()
            guard !isStopped, !Task.isCancelled, tabs.isEmpty else { return }
        }
        switch target {
        case .note(let path):
            open(path)
        case .dailyNote:
            break
        case .newNote:
            let path = await createNote(named: String(localized: "Untitled"), in: "", opening: false)
            guard let path, !isStopped, !Task.isCancelled, tabs.isEmpty else { return }
            open(path)
        }
    }

    /// Starts ``openEmptyWindowTarget()``; `emptyWindowTask` lets a test wait for it.
    func openEmptyWindowTargetSoon() {
        guard fillsEmptyWindow else { return }
        emptyWindowTask?.cancel()
        emptyWindowTask = Task { [weak self] in await self?.openEmptyWindowTarget() }
    }
}
