import Foundation
import VaultKit

// Tabs, back / forward and the restored workspace of a `VaultSession` (docs/09).
//
// Only the note of the active tab has an editor. Switching tabs, going back or closing a tab closes the
// editor of the note it leaves, which writes its unsaved changes first (as switching notes does).

extension VaultSession {
    var activeTabIndex: Int? { tabs.firstIndex { $0.id == activeTabID } }

    public var activeTab: NoteTab? { activeTabIndex.map { tabs[$0] } }

    private func noteExists(in root: TreeItem) -> (String) -> Bool {
        { root.item(at: $0)?.kind == .note }
    }

    // MARK: Back and forward

    /// ⌘[: the note before this one in the history of the active tab.
    public var canGoBack: Bool { activeTab?.history.canGoBack(exists: noteExists(in: root)) ?? false }

    /// ⌘]: the note after this one in the history of the active tab.
    public var canGoForward: Bool { activeTab?.history.canGoForward(exists: noteExists(in: root)) ?? false }

    public func goBack() {
        step { history, exists in history.back(exists: exists) }
    }

    public func goForward() {
        step { history, exists in history.forward(exists: exists) }
    }

    private func step(_ move: (inout NavigationHistory, (String) -> Bool) -> NoteLocation?) {
        guard let index = activeTabIndex else { return }
        recordCaret()
        let exists = noteExists(in: root)
        guard let location = move(&tabs[index].history, exists) else { return }
        showLocation(location)
        persistWorkspace()
    }

    // MARK: Opening in tabs

    /// A note was opened in the active tab (a tab is created when there is none): it goes into its history.
    func navigate(to path: String) {
        guard !pathsBeingLocked.contains(VaultPath.normalized(path)) else { return }
        if activeTabIndex == nil { insertTab() }
        guard let index = activeTabIndex else { return }
        recordCaret()
        tabs[index].history.visit(path)
        startOpening(path)
        persistWorkspace()
    }

    /// Adds an empty tab after the active one and makes it active. The shown note stays until the tab opens
    /// another one.
    func insertTab() {
        recordCaret()
        let tab = NoteTab()
        if let index = activeTabIndex {
            tabs.insert(tab, at: index + 1)
        } else {
            tabs.append(tab)
        }
        activeTabID = tab.id
        persistWorkspace()
    }

    /// ⌘T: a new empty tab.
    public func newTab() {
        insertTab()
        showEmpty()
    }

    /// Makes a tab the active one and shows its note.
    public func activateTab(_ id: UUID) {
        // The active tab is activated again to leave a task view or a saved view and show its note.
        guard id != activeTabID || taskView != nil || openView != nil, let tab = tabs.first(where: { $0.id == id })
        else { return }
        recordCaret()
        activeTabID = id
        if let location = tab.history.current { showLocation(location) } else { showEmpty() }
        persistWorkspace()
    }

    /// ⌃Tab.
    public func nextTab() { cycleTab(by: 1) }

    /// ⌃⇧Tab.
    public func previousTab() { cycleTab(by: -1) }

    private func cycleTab(by offset: Int) {
        guard tabs.count > 1, let index = activeTabIndex else { return }
        activateTab(tabs[(index + offset + tabs.count) % tabs.count].id)
    }

    /// ⌘W: closes the active tab. Unsaved changes of its note are written first.
    public func closeActiveTab() {
        if let id = activeTabID { closeTab(id) }
    }

    public func closeTab(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let wasActive = id == activeTabID
        if wasActive { recordCaret() }
        tabs.remove(at: index)
        if wasActive {
            if tabs.isEmpty {
                activeTabID = nil
                showEmpty()
            } else {
                let next = tabs[min(index, tabs.count - 1)]
                activeTabID = next.id
                if let location = next.history.current { showLocation(location) } else { showEmpty() }
            }
        }
        persistWorkspace()
    }

    /// Closes every tab but `id`, which becomes the active one.
    public func closeOtherTabs(keeping id: UUID) {
        guard let kept = tabs.first(where: { $0.id == id }) else { return }
        activateTab(id)
        tabs = [kept]
        persistWorkspace()
    }

    /// Shows the note of a history entry without touching the history.
    func showLocation(_ location: NoteLocation) {
        expandAncestors(of: location.path)
        selection = location.path
        startOpening(location.path, line: location.line)
    }

    /// An empty tab: no note in the editor.
    func showEmpty() {
        noteTask?.cancel()
        pendingReveal = nil
        openAttachmentPath = nil
        taskView = nil
        openView = nil
        closeOpenNote()
        note = .none
    }

    /// Stores where the caret is in the history entry of the note that is open.
    func recordCaret() {
        // The caret line of a locked note is not stored (docs/16): it would tell something about the content.
        guard let note = openNote, !isLockedPath(note.path), let index = activeTabIndex,
            let current = tabs[index].history.current,
            VaultPath.normalized(current.path) == VaultPath.normalized(note.path)
        else { return }
        tabs[index].history.updateCurrentLine(note.caretLine)
    }

    // MARK: Workspace

    /// Remembers the tabs and the expanded folders for the next start.
    func persistWorkspace() {
        guard workspaceReady, let store = workspaceStore else { return }
        store.save(
            SavedWorkspace(tabs: tabs, activeTab: activeTabID, expanded: expanded.sorted()), vault: vault.id)
    }

    /// Restores the tabs and the expanded folders of the last session; what no longer exists is dropped.
    func restoreWorkspace() {
        defer { workspaceReady = true }
        guard let saved = workspaceStore?.load(vault: vault.id) else { return }
        let exists = noteExists(in: root)
        for path in saved.expanded where !path.isEmpty && root.item(at: path)?.isFolder == true {
            expanded.insert(path)
        }
        rebuildRows()
        var restored: [NoteTab] = []
        for var tab in saved.tabs {
            let wasEmpty = tab.history.entries.isEmpty
            tab.history.prune(exists: exists)
            if wasEmpty || !tab.history.entries.isEmpty { restored.append(tab) }
        }
        guard !restored.isEmpty else { return }
        tabs = restored
        let active = restored.first { $0.id == saved.activeTab } ?? restored[0]
        activeTabID = active.id
        if let location = active.history.current { showLocation(location) } else { showEmpty() }
    }
}
