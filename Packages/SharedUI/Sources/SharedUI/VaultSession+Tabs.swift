import EditorKit
import Foundation
import VaultKit
import ViewsKit

// Tabs, back / forward and the restored workspace of a `VaultSession` (docs/09).
//
// Only the note of the active tab has an editor. Switching tabs, going back or closing a tab closes the
// editor of the note it leaves, which writes its unsaved changes first (as switching notes does).

extension VaultSession {
    /// Vault-relative path of the open note.
    public var openNotePath: String? { note.path }

    /// The language of the file in the editor when it is a diagram source and not a note (docs/03).
    public var openDiagram: DiagramFile? { openNote.flatMap { DiagramFile(fileName: $0.path) } }

    var activeTabIndex: Int? { tabs.firstIndex { $0.id == activeTabID } }

    public var activeTab: NoteTab? { activeTabIndex.map { tabs[$0] } }

    /// Also the folder of a journal, which a tab shows as its page.
    private func noteExists(in root: TreeItem) -> (String) -> Bool {
        { path in root.item(at: path).map { $0.opensInEditor || $0.isFolder } ?? false }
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
        // As above: a typed property keeps the tab before the history moves away from its note.
        commitPendingForms()
        guard let index = activeTabIndex else { return }
        recordCaret()
        let exists = noteExists(in: root)
        guard let location = move(&tabs[index].history, exists) else { return }
        showLocation(location)
        persistWorkspace()
    }

    // MARK: Opening in tabs

    /// A note was opened: it goes into the history of the tab a plain opening uses (``useTabForPlainOpening()``).
    func navigate(to path: String) {
        guard !isHeldByMove(path) else { return }
        // A note that another tab shows is not opened twice: that tab is activated.
        let existing = tabShowing(path)
        if let existing, existing != activeTabID {
            focusTab(existing, line: nil)
            return
        }
        // The note the active tab shows already stays in it.
        // What was typed in a field and not confirmed is written first: it can make the tab a permanent one.
        commitPendingForms()
        if existing == nil { useTabForPlainOpening() }
        guard let index = activeTabIndex else { return }
        recordCaret()
        tabs[index].history.visit(path)
        startOpening(path)
        persistWorkspace()
    }

    /// Makes the tab a plain opening goes to the active one (docs/09): the active tab when it is temporary (or
    /// still empty), else the temporary tab of the window, else a new temporary tab next to the active one. A
    /// permanent tab is never replaced. Without tabs (iPhone and iPad) the one tab takes everything.
    private func useTabForPlainOpening() {
        guard abilities.showsTabs else {
            if activeTabIndex == nil { insertTab() }
            return
        }
        if let index = activeTabIndex, tabs[index].isTemporary || tabs[index].history.entries.isEmpty { return }
        if let temporary = tabs.first(where: \.isTemporary) {
            recordCaret()
            activeTabID = temporary.id
            return
        }
        insertTab(temporary: true)
    }

    /// The temporary tab `id` becomes a permanent one: its note was edited, the tab was moved or double-clicked,
    /// or a new tab was asked for.
    public func keepTab(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }), tabs[index].isTemporary else { return }
        tabs[index].isTemporary = false
        persistWorkspace()
    }

    /// The person changed the text of the note at `path` (changes from outside do not come here).
    func noteWasEdited(_ path: String) {
        if let id = tabShowing(path) { keepTab(id) }
    }

    /// Moves the tab `id` by `places` in the bar (a drag); a moved tab is kept.
    public func moveTab(_ id: UUID, by places: Int) {
        guard let from = tabs.firstIndex(where: { $0.id == id }) else { return }
        // Any drag keeps the tab, also one too short to change its place.
        keepTab(id)
        let target = min(max(from + places, 0), tabs.count - 1)
        guard target != from else { return }
        tabs.insert(tabs.remove(at: from), at: target)
        persistWorkspace()
    }

    /// The tab whose current note is `path`, preferring the active tab.
    func tabShowing(_ path: String) -> UUID? {
        let key = VaultPath.normalized(path)
        let matches = tabs.filter { $0.path.map { VaultPath.normalized($0) } == key }
        return matches.first { $0.id == activeTabID }?.id ?? matches.first?.id
    }

    /// The tab whose current place is the view, preferring the active tab.
    func tabShowing(view: ViewTarget) -> UUID? {
        let matches = tabs.filter { $0.view == view }
        return matches.first { $0.id == activeTabID }?.id ?? matches.first?.id
    }

    /// Opens a view in a tab of its own (an empty active tab is used); a view that a tab shows already is
    /// activated instead.
    func openInTab(_ target: ViewTarget) {
        guard abilities.showsViews else { return }
        if !abilities.showsTabs {
            recordCaret()
            if activeTabIndex == nil { insertTab() }
            guard let index = activeTabIndex else { return }
            tabs[index].history.visit(view: target)
            showView(target)
            persistWorkspace()
            return
        }
        if let existing = tabShowing(view: target) {
            focusTab(existing, line: nil)
            return
        }
        recordCaret()
        // An empty tab takes the view, and the tab of a habit or a journal takes the next one.
        let takesIt = activeTab.map { tab in
            tab.history.entries.isEmpty || target.habitPath != nil && tab.view?.habitPath != nil
                || target.journalPath != nil && tab.view?.journalPath != nil
        }
        if takesIt != true {
            insertTab()
        }
        guard let index = activeTabIndex else { return }
        tabs[index].history.visit(view: target)
        tabs[index].isTemporary = false
        showView(target)
        persistWorkspace()
    }

    /// Shows a view in the middle column without touching the history. Only notes have an editor, so the open
    /// note is closed (its unsaved changes are written first).
    func showView(_ target: ViewTarget) {
        placeShownCount += 1
        noteTask?.cancel()
        pendingReveal = nil
        dropExternalFile(because: "a view opened")
        openAttachmentPath = nil
        commitPendingForms()
        closeOpenNote()
        note = .none
        switch target {
        case .tasks(let kind):
            openView = nil
            if let taskView {
                taskView.select(kind)
            } else {
                taskView = TaskViewModel(session: self, kind: kind)
            }
        case .saved(let name):
            taskView = nil
            guard let saved = try? SavedViewStore(vault: vault).load(name: name),
                case .success(let definition) = saved.parsedDefinition()
            else {
                openView = nil
                return
            }
            present(savedViewModel(name: name, text: saved.definition, definition: definition))
        case .habit, .journal:
            // The window shows them by ``shownHabitPath`` and ``shownJournalPath``; the pages read the vault themselves.
            taskView = nil
            openView = nil
        case .draft(let id):
            taskView = nil
            guard let model = draftViews[id] else {
                openView = nil
                return
            }
            present(model)
        }
    }

    /// The model of a saved view shown in the active tab. The tab keeps its model, so what was edited in it (and not
    /// saved) is still there when the tab is shown again. A view without edits is read again when its file changed.
    private func savedViewModel(name: String, text: String, definition: ViewDefinition) -> ViewPanelModel {
        let fresh = {
            ViewPanelModel(
                vault: self.vault, index: self.index, definition: definition, name: name, sourceText: text,
                now: self.now)
        }
        guard let tab = activeTabID else { return fresh() }
        if let model = savedViewsWatch.models[tab], model.name == name {
            if model.hasEdits || model.savedText == text { return model }
        }
        let model = fresh()
        savedViewsWatch.models[tab] = model
        return model
    }

    /// The view of tasks of the active tab shows another one (another tag was chosen in its filter): the tab's
    /// place follows, and a tab that shows that view already is merged with it.
    func taskViewKindDidChange(to kind: TaskViewKind) {
        guard let index = activeTabIndex, case .tasks? = tabs[index].view else { return }
        tabs[index].history.setCurrentView(.tasks(kind))
        mergeDuplicateTabs()
        persistWorkspace()
    }

    private func present(_ model: ViewPanelModel) {
        // The index may have been opened while the view was in a tab that was not shown.
        model.index = index
        model.isBeingLocked = { [weak self] in self?.isHeldByMove($0) ?? false }
        openView = model
        selection = nil
        Task { await model.reload() }
    }

    /// Forgets the drafts that no tab can show any more.
    func pruneDrafts() {
        var used: Set<UUID> = []
        for tab in tabs {
            for case .draft(let id)? in tab.history.entries.map(\.view) { used.insert(id) }
        }
        draftViews = draftViews.filter { used.contains($0.key) }
        let tabIDs = Set(tabs.map(\.id))
        savedViewsWatch.models = savedViewsWatch.models.filter { tabIDs.contains($0.key) }
    }

    /// Switches to a tab that shows the note already; `line` (0-based) moves its position in the note.
    func focusTab(_ id: UUID, line: NoteLine?) {
        guard let target = tabs.firstIndex(where: { $0.id == id }) else { return }
        recordCaret()
        // The history keeps lines of the editor text (the caret). A line of the file stands there until the editor
        // places it (the reveal below) and the caret is recorded again.
        if let line { tabs[target].history.updateCurrentLine(line.rawValue) }
        tabs[target].history.setEntryMode(nil)
        activeTabID = id
        if let location = tabs[target].history.current {
            showLocation(location)
            // A line past the top is revealed by showLocation; the top (line 0) and a line of the file are asked for
            // here.
            if let line, location.view == nil, line.rawValue == 0 || line.isDisk {
                pendingReveal = (location.path, line)
                applyPendingReveal(location.path)
            }
        }
        persistWorkspace()
    }

    /// Closes tabs that show the same note as another one (a tab restored, a note renamed or moved). The
    /// active tab is the one that stays, otherwise the first. Returns whether a tab was closed.
    @discardableResult
    func mergeDuplicateTabs() -> Bool {
        func key(_ tab: NoteTab) -> String? {
            if let view = tab.view { return "view:\(view)" }
            return tab.path.map { "note:" + VaultPath.normalized($0) }
        }
        var keepers: [String: UUID] = [:]
        for tab in tabs {
            guard let key = key(tab) else { continue }
            if keepers[key] == nil || tab.id == activeTabID { keepers[key] = tab.id }
        }
        let before = tabs.count
        // A merged tab stays permanent when one of those it stands for was.
        for tab in tabs where !tab.isTemporary {
            if let key = key(tab), let kept = tabs.firstIndex(where: { $0.id == keepers[key] }) {
                tabs[kept].isTemporary = false
            }
        }
        tabs.removeAll { tab in
            guard let key = key(tab) else { return false }
            return keepers[key] != tab.id
        }
        return tabs.count != before
    }

    /// Adds a tab after the active one and makes it active. The caller fills it at once (a tab never stays empty):
    /// the shown note stays until the tab opens another one.
    func insertTab(temporary: Bool = false) {
        recordCaret()
        let tab = NoteTab(isTemporary: temporary)
        if let index = activeTabIndex {
            tabs.insert(tab, at: index + 1)
        } else {
            tabs.append(tab)
        }
        activeTabID = tab.id
        persistWorkspace()
    }

    /// Makes a tab the active one and shows its note.
    public func activateTab(_ id: UUID) {
        // The active tab is activated again to leave a task view, a saved view or a file from outside the vault.
        guard id != activeTabID || taskView != nil || openView != nil || externalFile != nil,
            let tab = tabs.first(where: { $0.id == id })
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
        pruneDrafts()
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

    /// Closes the tabs `ids` at once (their note went to the trash). When the active tab is among them, the tab that
    /// took its place is shown, or nothing when no tab is left (the window is empty, docs/09).
    func closeTabs(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let activeIsClosed = activeTabID.map(ids.contains) ?? false
        let position = activeTabIndex.map { index in tabs[..<index].filter { !ids.contains($0.id) }.count } ?? 0
        tabs.removeAll { ids.contains($0.id) }
        pruneDrafts()
        if activeIsClosed {
            if tabs.isEmpty {
                activeTabID = nil
                showEmpty()
            } else {
                let next = tabs[min(position, tabs.count - 1)]
                activeTabID = next.id
                if let location = next.history.current { showLocation(location) } else { showEmpty() }
            }
        }
        persistWorkspace()
    }

    /// The note of the open tab vanished from the disk (deleted by another program, a sync or the MCP server): its
    /// tabs are closed, no empty tab stays. A note with unsaved changes keeps its tab (the text must not be lost).
    func closeTabsOfVanishedNote(_ path: String) {
        guard managesTabs, openNote?.path != path else { return }
        // An in-app rename or move: the watcher can see the old path vanish before the tabs are remapped, and the
        // tab has to follow the note, not close.
        guard !pathsInRefactor.contains(where: { VaultPath.isDescendant(path, of: $0) }) else { return }
        let showing = tabs.filter { $0.path == path }.map(\.id)
        for index in tabs.indices { tabs[index].history.removeNotes(under: path) }
        closeTabs(Set(showing))
    }

    /// Closes every tab but `id`, which becomes the active one.
    public func closeOtherTabs(keeping id: UUID) {
        guard let kept = tabs.first(where: { $0.id == id }) else { return }
        activateTab(id)
        tabs = [kept]
        pruneDrafts()
        persistWorkspace()
    }

    /// Shows the note of a history entry without touching the history.
    func showLocation(_ location: NoteLocation) {
        if let view = location.view {
            showView(view)
            return
        }
        expandAncestors(of: location.path)
        selection = location.path
        startOpening(location.path, line: .editor(EditorLine(location.line)))
    }

    /// An empty tab: no note in the editor.
    func showEmpty() {
        noteTask?.cancel()
        pendingReveal = nil
        dropExternalFile(because: "an empty tab shown")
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
        tabs[index].history.updateCurrentLine(note.caretLine.value)
    }

    // MARK: Workspace

    /// Remembers the tabs and the expanded folders for the next start.
    func persistWorkspace() {
        guard workspaceReady, let store = workspaceStore else { return }
        store.save(
            SavedWorkspace(tabs: tabs, activeTab: activeTabID, expanded: expanded.sorted()),
            vault: vault.id)
    }

    /// Restores the tabs and the expanded folders of the last session; what no longer exists is dropped. Without
    /// tabs only the folders come back.
    func restoreWorkspace(withTabs: Bool = true) {
        defer { workspaceReady = true }
        guard let saved = workspaceStore?.load(vault: vault.id) else { return }
        let exists = noteExists(in: root)
        for path in saved.expanded where !path.isEmpty && root.item(at: path)?.isFolder == true {
            expanded.insert(path)
        }
        rebuildRows()
        guard withTabs else { return }
        var restored: [NoteTab] = []
        for var tab in saved.tabs {
            tab.history.prune(exists: exists)
            // A view saved in a tab (by an earlier version) would only close the note where it cannot be shown.
            if !abilities.showsViews { tab.history.removeViews() }
            // A tab without content (saved by an older version) is not restored.
            // At most one temporary tab, and none where there are no tabs.
            if !abilities.showsTabs || restored.contains(where: \.isTemporary) { tab.isTemporary = false }
            if !tab.history.entries.isEmpty { restored.append(tab) }
        }
        guard !restored.isEmpty else { return }
        tabs = restored
        let active = restored.first { $0.id == saved.activeTab } ?? restored[0]
        activeTabID = active.id
        mergeDuplicateTabs()
        // A card shown before the start keeps its place; closing it shows what the active tab has.
        guard externalFile == nil else { return }
        if let location = active.history.current { showLocation(location) } else { showEmpty() }
    }
}
