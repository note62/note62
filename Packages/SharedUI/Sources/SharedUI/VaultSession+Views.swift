import Foundation
import VaultKit
import ViewsKit

/// A saved view in the sidebar (docs/18). A file this version cannot read is listed, so the user sees it is
/// there, but it cannot be opened.
public struct SavedViewItem: Identifiable, Hashable, Sendable {
    public let name: String
    public let isReadable: Bool
    /// The layout of the definition; nil when the file cannot be read.
    public let layout: ViewLayout?

    public var id: String { name }

    /// Whether the view shows tasks (a board of tasks, a calendar): it is listed in the Tasks section too.
    /// A view that cannot be read is not.
    public var isTaskView: Bool { layout?.showsTasks ?? false }

    public init(name: String, isReadable: Bool, layout: ViewLayout? = nil) {
        self.name = name
        self.isReadable = isReadable
        self.layout = layout
    }
}

public enum ViewSaveError: Error, Sendable, Hashable {
    /// A view of that name is saved already (and is not the open one).
    case exists(String)
    /// The text of the definition is not valid, so it is not saved.
    case invalidDefinition(ViewDefinitionError)
    /// The file of the view has another text than the one the view was opened or saved with (another window or a
    /// synchronized device changed it): saving would replace that change.
    case changedOnDisk(String)
    /// The file of the view is gone (another window deleted or renamed it): saving would make it again.
    case missing(String)
    /// The file of the view cannot be read (it is damaged, written by a newer version, or holds another name):
    /// saving can only replace it, and only when the user says so.
    case unreadable(String)
}

/// The kinds of new views the app offers, with a definition to start from.
public enum NewViewKind: String, CaseIterable, Sendable {
    case table
    case noteBoard
    case taskBoard
    case calendar

    /// The body of the `view` block the new view starts with; the user edits it.
    public var template: String {
        // In the writing of the editor of the view (`blockText`), so its controls work on a new view at once.
        if case .success(let definition) = ViewDefinition.parse(block: source) { return definition.blockText }
        return source
    }

    private var source: String {
        switch self {
        case .table: "type: table\ncolumns: [title, status, due]\nsort: modified desc"
        case .noteBoard: "type: kanban\nitems: notes\nby: status"
        case .taskBoard: "type: kanban\nitems: tasks"
        case .calendar: "type: calendar"
        }
    }
}

/// Views (docs/18): opening, creating and saving them. The model of an open view is ``ViewPanelModel``.
/// What the session keeps to read the saved views: the task that looks for changes of the folder, and how many
/// reads of the list were started.
@MainActor
final class SavedViewsWatch {
    var task: Task<Void, Never>?
    var refreshes = 0
    /// The models of the saved views shown in tabs, by the id of the tab, so that the edits of the definition in a
    /// tab are not lost when another tab is shown.
    var models: [UUID: ViewPanelModel] = [:]
}

extension VaultSession {
    // MARK: Saved views

    /// Reads the list of `.note62/views` again.
    public func refreshSavedViews() {
        let vault = vault
        // Reads can overlap; only the newest one may set the list (an older one can finish later).
        savedViewsWatch.refreshes += 1
        let mine = savedViewsWatch.refreshes
        Task { [weak self] in
            let listed = await Task.detached(priority: .utility) { () -> [SavedViewItem] in
                let entries = (try? SavedViewStore(vault: vault).list()) ?? []
                return entries.map { entry in
                    var layout: ViewLayout?
                    if case .success(let view) = entry.view, case .success(let definition) = view.parsedDefinition() {
                        layout = definition.layout
                    }
                    return SavedViewItem(name: entry.name, isReadable: layout != nil, layout: layout)
                }
            }.value
            guard let self, mine == savedViewsWatch.refreshes else { return }
            savedViews = listed
            savedViewsRevision += 1
            reconcileOpenSavedViews()
        }
    }

    /// Reads the list, and again whenever the files of `.note62/views` change on disk (another window, a
    /// synchronized device). The vault watcher never reports `.note62/`, so the folder is compared at an interval;
    /// it holds a few small files. Starting it again replaces the running watch.
    func startSavedViewsWatch(interval: Duration = .seconds(2)) {
        savedViewsWatch.task?.cancel()
        refreshSavedViews()
        let vault = vault
        // The first state is read here, so a change made right after the call is seen.
        var last = Self.savedViewsSignature(vault)
        savedViewsWatch.task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                let current = await Task.detached(priority: .utility) { Self.savedViewsSignature(vault) }.value
                if current != last {
                    last = current
                    self.refreshSavedViews()
                }
            }
        }
    }

    func stopSavedViewsWatch() {
        savedViewsWatch.task?.cancel()
        savedViewsWatch.task = nil
    }

    /// Names, sizes and times of the files of `.note62/views`: it differs when a view was added, removed or changed.
    nonisolated static func savedViewsSignature(_ vault: Vault) -> [String] {
        let folder = vault.rootURL.appendingPathComponent(Vault.metadataFolderName, isDirectory: true)
            .appendingPathComponent(SavedViewStore.folderName, isDirectory: true)
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        return files.filter { $0.pathExtension == "json" }.map { file in
            let values = try? file.resourceValues(forKeys: Set(keys))
            let time = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
            return "\(file.lastPathComponent)|\(values?.fileSize ?? 0)|\(time)"
        }.sorted()
    }

    /// The saved views over tasks, in the order of the list: what the Tasks section of the sidebar shows.
    public var savedTaskViews: [SavedViewItem] { savedViews.filter(\.isTaskView) }

    // MARK: Opening

    /// Shows the saved view `name` in the middle column. Does nothing when it cannot be read.
    public func openSavedView(_ name: String) {
        guard let saved = try? SavedViewStore(vault: vault).load(name: name),
            case .success = saved.parsedDefinition()
        else { return }
        openInTab(.saved(name.precomposedStringWithCanonicalMapping))
    }

    /// The model of a view that is open in a tab and was not saved (the board and the calendar of the ribbon).
    public func draftModel(_ id: UUID) -> ViewPanelModel? { draftViews[id] }

    /// The title of the tab of a view that was not saved: the name of its kind, also when its model is not there.
    public func draftTitle(_ id: UUID) -> String {
        if let model = draftViews[id] { return model.title }
        if let kind = fixedViewDrafts[id] { return ViewTypeName.name(of: kind) }
        return String(localized: "View")
    }

    /// Shows the board or the calendar of tasks of the ribbon: the one that is already open in a tab is shown
    /// again, otherwise a new one is made (the views are not saved, docs/09).
    public func openFixedView(_ kind: NewViewKind) {
        if let tab = tabs.first(where: {
            if case .draft(let id)? = $0.view { return fixedViewDrafts[id] == kind && draftViews[id] != nil }
            return false
        }) {
            activateTab(tab.id)
            return
        }
        openNewView(kind)
        if case .draft(let id)? = activeTab?.view { fixedViewDrafts[id] = kind }
    }

    /// Whether the active tab shows the board or the calendar of tasks opened by `openFixedView(_:)`.
    public func isFixedViewActive(_ kind: NewViewKind) -> Bool {
        if case .draft(let id)? = activeTab?.view { return fixedViewDrafts[id] == kind }
        return false
    }

    /// Shows a new view made from `kind`.
    public func openNewView(_ kind: NewViewKind) {
        openNewView(definition: kind.template)
    }

    /// Shows a new view made from the body of a `view` block. Returns what is wrong with it (nothing is shown then).
    @discardableResult
    public func openNewView(definition text: String) -> ViewDefinitionError? {
        switch ViewDefinition.parse(block: text) {
        case .failure(let error):
            return error
        case .success(let definition):
            guard abilities.showsViews else { return nil }
            let id = UUID()
            // The text of the block is kept as it is (comments), until the user edits it.
            draftViews[id] = ViewPanelModel(
                vault: vault, index: index, definition: definition, sourceText: text, now: now)
            openInTab(.draft(id))
            return nil
        }
    }

    /// Closes the tab of the open view.
    public func closeView() {
        if activeTab?.view != nil { closeActiveTab() } else { openView = nil }
    }

    func refreshOpenView() {
        guard let model = openView else { return }
        // The index may have been opened after the view was.
        model.index = index
        model.scheduleReload()
    }

    // MARK: Saving

    /// Saves the open view under `name`. Saving the view under its own name replaces it; another view of that name
    /// is replaced only with `replacing`, so "Save As" cannot destroy a view by accident.
    /// - Throws: ``ViewSaveError/exists(_:)``, ``SavedViewError``, or a `VaultError`.
    public func saveOpenView(as name: String, replacing: Bool = false) throws {
        guard let model = openView else { return }
        // The file name is normalized (NFC); the view has the same name as its file.
        let name = name.precomposedStringWithCanonicalMapping
        let store = SavedViewStore(vault: vault)
        if !replacing, Self.sameName(model.name, name) {
            // Saving a view under its own name must not undo what happened to its file meanwhile.
            do {
                let current = try store.load(name: name)
                if let saved = model.savedText, !current.definition.utf8.elementsEqual(saved.utf8) {
                    throw ViewSaveError.changedOnDisk(name)
                }
            } catch SavedViewError.notFound {
                throw ViewSaveError.missing(name)
            } catch SavedViewError.nameMismatch(let file, let other) {
                // Another window renamed the view in its case only: this view follows, then saves under the new name.
                guard Self.caseOnly(file, other) else { throw ViewSaveError.unreadable(name) }
                applyRename(from: file, to: other)
                return try saveOpenView(as: other, replacing: replacing)
            } catch is SavedViewError {
                throw ViewSaveError.unreadable(name)
            }
        }
        if !replacing, !Self.sameName(model.name, name) {
            do {
                _ = try store.load(name: name)
                throw ViewSaveError.exists(name)
            } catch SavedViewError.notFound {
            } catch SavedViewError.invalidName {
                // `save` says what is wrong with the name.
            } catch let error as ViewSaveError {
                throw error
            } catch is SavedViewError {
                // A file that cannot be read is still a file of that name.
                throw ViewSaveError.exists(name)
            }
        }
        // The text is saved as the user wrote it (comments, the order of the keys), and only when it is valid.
        let text = model.sourceText
        if case .failure(let error) = ViewDefinition.parse(block: text) { throw ViewSaveError.invalidDefinition(error) }
        try store.save(SavedView(name: name, definitionText: text))
        model.didSave(as: name, text: text)
        // The tab of a view that was just saved shows it by its name from now on.
        if let index = activeTabIndex, tabs[index].view != nil {
            tabs[index].history.setCurrentView(.saved(name))
            // The tab keeps the model it has, now as a saved view, so what is edited next is not lost by switching tabs.
            savedViewsWatch.models[tabs[index].id] = model
            mergeDuplicateTabs()
            pruneDrafts()
            persistWorkspace()
        }
        refreshSavedViews()
    }

    public func deleteSavedView(_ name: String) throws {
        try SavedViewStore(vault: vault).delete(name: name)
        turnSavedViewIntoDraft(name)
        refreshSavedViews()
    }

    /// The saved view is gone (deleted here, or by another window or a device): the tabs that show it keep showing
    /// it, with what was edited in it, as a view that is not saved. Every entry of their history that shows it
    /// follows, so going back finds the view and not a file that is gone.
    func turnSavedViewIntoDraft(_ name: String) {
        var changed = false
        for tab in tabs.indices {
            let id = tabs[tab].id
            var model = savedViewsWatch.models[id].flatMap { Self.sameName($0.name, name) ? $0 : nil }
            if model == nil, id == activeTabID, let open = openView, Self.sameName(open.name, name) { model = open }
            guard let model else {
                // Nothing keeps the view of this tab (it shows another one): going back must not find the file.
                tabs[tab].history.removeView(.saved(name.precomposedStringWithCanonicalMapping))
                changed = true
                continue
            }
            model.didDelete()
            let draft = UUID()
            draftViews[draft] = model
            tabs[tab].history.replaceView(.saved(name.precomposedStringWithCanonicalMapping), with: .draft(draft))
            savedViewsWatch.models[id] = nil
            changed = true
        }
        if changed {
            _ = mergeDuplicateTabs()
            pruneDrafts()
            persistWorkspace()
        }
    }

    /// Whether a tab other than the active one shows the saved view `name`; saving another view under that name
    /// replaces it and closes that tab (with what was edited in it).
    public func otherTabShows(savedView name: String) -> Bool {
        tabs.contains { tab in
            if tab.id == activeTabID { return false }
            if case .saved(let shown)? = tab.view { return Self.sameName(shown, name) }
            return false
        }
    }

    /// The views of the tabs after the list of the saved views was read again: a view whose file is gone becomes a
    /// view that is not saved, and one without edits shows the new text of its file (another window or a device
    /// changed it). A view with edits keeps them; saving it asks first.
    func reconcileOpenSavedViews() {
        let store = SavedViewStore(vault: vault)
        var models = Array(savedViewsWatch.models.values)
        if let openView, !models.contains(where: { $0 === openView }) { models.append(openView) }
        for model in models {
            guard let name = model.name else { continue }
            do {
                let current = try store.load(name: name)
                if let saved = model.savedText, !model.hasEdits, !current.definition.utf8.elementsEqual(saved.utf8) {
                    Task { await model.adoptFileText(current.definition) }
                }
            } catch SavedViewError.notFound {
                turnSavedViewIntoDraft(name)
            } catch SavedViewError.nameMismatch(let file, let other) where Self.caseOnly(file, other) {
                // Another window changed the case of the name (a file system that ignores the case reads the old
                // name from the renamed file): that is a rename.
                applyRename(from: file, to: other)
            } catch {
                continue
            }
        }
    }

    /// Gives a saved view another name. The tabs that show it show it under the new name, and what was edited in them
    /// stays. Notes that refer to the view by its name (`view: <name>`) are not rewritten (docs/18).
    /// - Throws: ``ViewSaveError/exists(_:)`` when another view has the new name, ``SavedViewError`` (an invalid
    ///   name, a view this version cannot read), or a `VaultError`.
    public func renameSavedView(_ old: String, to new: String) throws {
        let old = old.precomposedStringWithCanonicalMapping
        let new = new.precomposedStringWithCanonicalMapping
        guard old != new else { return }
        do {
            try SavedViewStore(vault: vault).rename(from: old, to: new)
        } catch SavedViewError.exists(let name) {
            throw ViewSaveError.exists(name)
        }
        applyRename(from: old, to: new)
        refreshSavedViews()
    }

    /// The tabs that show the saved view `old` show it under `new` from now on.
    private func applyRename(from old: String, to new: String) {
        let old = old.precomposedStringWithCanonicalMapping
        let new = new.precomposedStringWithCanonicalMapping
        for index in tabs.indices { tabs[index].history.renameView(old, to: new) }
        for model in openViewModels where Self.sameName(model.name, old) { model.didRename(to: new) }
        persistWorkspace()
    }

    private static func caseOnly(_ lhs: String, _ rhs: String) -> Bool {
        let (lhs, rhs) = (lhs.precomposedStringWithCanonicalMapping, rhs.precomposedStringWithCanonicalMapping)
        return lhs != rhs && lhs.lowercased() == rhs.lowercased()
    }

    /// The models of the views that are open in a tab (the one shown and the ones of the other tabs).
    private var openViewModels: [ViewPanelModel] {
        var models = Array(savedViewsWatch.models.values)
        if let openView, !models.contains(where: { $0 === openView }) { models.append(openView) }
        return models
    }

    private static func sameName(_ lhs: String?, _ rhs: String) -> Bool {
        lhs?.precomposedStringWithCanonicalMapping == rhs.precomposedStringWithCanonicalMapping
    }
}

extension VaultSession {
    /// What the middle column shows now, for the left panel that follows it (`SidebarFollow`).
    public var activeContent: ActiveContent {
        // A file from outside the vault is shown over the tab (which may hold a view of tasks): the tree of notes
        // is what the user picks the folder of a copy in (#820).
        if externalFile != nil { return .note }
        if openAttachmentPath != nil { return .attachment }
        switch activeTab?.view {
        // The list of habits is in the section of the tasks.
        case .tasks?, .habit?: return .taskView
        case .journal?: return .journal
        case .saved?, .draft?: return .view(showsTasks: openView?.definition.isTaskView ?? false)
        case nil: return activeTab?.path == nil ? .none : .note
        }
    }
}

extension VaultSession {
    /// Shows the note or attachment of the middle column in the tree of files (its folders open, the row
    /// selected) without opening anything: the left panel follows the content (`SidebarFollow`).
    public func revealActiveFileInTree() {
        guard let path = openAttachmentPath ?? activeTab?.path, root.item(at: path) != nil else { return }
        expandAncestors(of: path)
        selection = path
    }
}
