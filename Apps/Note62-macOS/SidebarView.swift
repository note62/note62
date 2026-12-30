import AppKit
import GitKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// The panel next to the ribbon (docs/09): a header at the height of the top bar, the content of the section the
/// ribbon picked and the vault switcher at the bottom. Drawn by hand instead of a `List`, so that the rows look
/// like the design (the selection is a soft accent tile, not the system highlight); the keyboard (arrows) works
/// as in a list.
struct SidebarView: View {
    let session: VaultSession
    let model: AppModel
    let section: SidebarSection
    let width: CGFloat
    @Binding var lockFlow: LockFlow?
    @Binding var refactor: RefactorModel?
    /// Set for the floating layer: the pin in the header docks the panel.
    var pin: (() -> Void)?
    /// Set for the docked panel: the unpin button in the header hides it.
    var unpin: (() -> Void)?
    /// The files tree takes the keyboard focus when it appears (the layer has just opened).
    var takesFocus = false
    /// Shows the notes with a tag (a search of the vault).
    let openTag: (String) -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 0) {
            SidebarHeader(session: session, section: section, pin: pin, unpin: unpin).chromeArea(.toolbar)
            Group {
                switch section {
                case .files:
                    FilesSidebar(session: session, lockFlow: $lockFlow, refactor: $refactor, takesFocus: takesFocus)
                case .favorites: FavoritesSection(session: session)
                case .recent: RecentSection(session: session)
                case .tasks: TaskViewsSection(session: session)
                case .views: SavedViewsSection(session: session)
                case .journals: JournalsSection(session: session).id(ObjectIdentifier(session))
                // Another session is another view, so that it counts as a panel that appeared.
                case .tags: TagsSection(session: session, openTag: openTag).id(ObjectIdentifier(session))
                }
            }
            .frame(maxHeight: .infinity)
            SidebarFooter(session: session, model: model)
        }
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Vault"))
    }
}

/// The bottom of the panel under every section: the trash and the vault switcher under it, as wide as the panel.
private struct SidebarFooter: View {
    let session: VaultSession
    let model: AppModel
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 0) {
            SidebarTrashRow()
                .padding(.horizontal, 6)
                .padding(.top, 4)
                .padding(.bottom, 3)
            // The trash and the vault switcher are separate things: a line across the panel between them.
            ThinDivider(palette: chrome)
            VaultPicker(session: session, model: model)
                .padding(.horizontal, 6)
                .padding(.top, 3)
                .padding(.bottom, 4)
        }
        .overlay(alignment: .top) { ThinDivider(palette: chrome) }
    }
}

/// The top of the panel, 44 pt like the top bar. The traffic lights hang over its left end, so the
/// icons of the section start after them; the button that hides or docks the panel sits at the right end.
private struct SidebarHeader: View {
    let session: VaultSession
    let section: SidebarSection
    let pin: (() -> Void)?
    let unpin: (() -> Void)?
    @Environment(\.chrome) private var chrome
    @Environment(\.newItemBinding) private var newItem
    @AppStorage("sidebarSort") private var sortRaw = TreeSortOrder.nameAscending.rawValue
    @AppStorage("tagsSort") private var tagSortRaw = TagSortOrder.frequency.rawValue
    @AppStorage("favoritesSort") private var favoritesSortRaw = FavoriteOrder.custom.rawValue
    @AppStorage(RibbonLabels.storageKey) private var ribbonShowsLabels = RibbonLabels.shownByDefault

    private var sort: TreeSortOrder { TreeSortOrder(rawValue: sortRaw) ?? .nameAscending }

    var body: some View {
        HStack(spacing: 2) {
            // The icons of the section start after the traffic lights, the button of the panel is at the right end.
            HStack(spacing: 2) { sectionIcons }
                .padding(.leading, RibbonMetrics(showsLabels: ribbonShowsLabels).sidebarHeaderLeading)
            Spacer(minLength: 0)
            panelButton
        }
        .padding(.horizontal, RibbonMetrics.headerPadding)
        .frame(height: WindowChrome.barHeight)
        .background { WindowDragArea() }
        .overlay(alignment: .bottom) { ThinDivider(palette: chrome) }
    }

    /// The icons of the section (none of them has a title: the ribbon already says which section is open).
    @ViewBuilder private var sectionIcons: some View {
        if section == .files {
            HeaderIconButton(symbol: .newNote, label: "New Note", help: "New Note (⌘N)") {
                newItem?.wrappedValue = session.newItemModel(.note)
            }
            HeaderIconButton(symbol: .newFolder, label: "New Folder") {
                let name = String(localized: "New Folder")
                Task { await session.createFolder(named: name, in: session.newNoteFolder) }
            }
            sortMenu
            HeaderIconButton(symbol: .chevronsUpDown, label: "Collapse All") {
                session.collapseAll()
            }
        } else if section == .views {
            NewViewMenu(session: session)
        } else if section == .tasks {
            NewTaskButton(session: session)
        } else if section == .tags {
            tagSortMenu
        } else if section == .favorites {
            favoritesSortMenu
        }
    }

    /// The floating layer docks the panel again; the docked panel hides (unpins) itself.
    @ViewBuilder private var panelButton: some View {
        if let pin {
            HeaderIconButton(
                symbol: .leftPanelOpen, label: "Pin Sidebar", help: "Keep the sidebar next to the note (⌃⌘S)",
                action: pin)
        } else if let unpin {
            HeaderIconButton(
                symbol: .leftPanelClose, label: "Hide Sidebar",
                help: "Hide the sidebar; the ribbon opens it over the note (⌃⌘S)", action: unpin)
        }
    }

    /// The order of the list of tags, kept apart from the order of the files.
    private var tagSortMenu: some View {
        Menu {
            SortChoice("Name (A to Z)", value: TagSortOrder.name.rawValue, selection: $tagSortRaw)
            SortChoice("Frequency (most notes first)", value: TagSortOrder.frequency.rawValue, selection: $tagSortRaw)
        } label: {
            HeaderIcon(symbol: .sort)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("Sort")
        .accessibilityLabel(Text("Sort"))
    }

    /// The order of the favorites: the user's own (dragging), by name, by the last change.
    private var favoritesSortMenu: some View {
        Menu {
            SortChoice("Custom order", value: FavoriteOrder.custom.rawValue, selection: $favoritesSortRaw)
            SortChoice("Name (A to Z)", value: FavoriteOrder.name.rawValue, selection: $favoritesSortRaw)
            SortChoice(
                "Last modified (newest first)", value: FavoriteOrder.modified.rawValue, selection: $favoritesSortRaw)
        } label: {
            HeaderIcon(symbol: .sort)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("Sort")
        .accessibilityLabel(Text("Sort"))
    }

    private var sortMenu: some View {
        Menu {
            SortChoice("Name (A to Z)", value: TreeSortOrder.nameAscending.rawValue, selection: $sortRaw)
            SortChoice("Name (Z to A)", value: TreeSortOrder.nameDescending.rawValue, selection: $sortRaw)
        } label: {
            HeaderIcon(symbol: .sort)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("Sort")
        .accessibilityLabel(Text("Sort"))
        .onChange(of: sortRaw, initial: true) { session.sortOrder = sort }
    }
}

/// One choice of a sort menu: a menu item that has a checkmark when it is the current one. Choosing the current one
/// again changes nothing.
private struct SortChoice: View {
    let title: LocalizedStringKey
    let value: String
    @Binding var selection: String

    init(_ title: LocalizedStringKey, value: String, selection: Binding<String>) {
        self.title = title
        self.value = value
        self._selection = selection
    }

    var body: some View {
        Toggle(
            isOn: Binding(
                get: { selection == value },
                set: { if $0 { selection = value } })
        ) {
            Text(title)
        }
    }
}

/// The compact tree of the vault: icons per kind, a chevron on folders, the active item tinted. Drag and drop,
/// the keyboard and the context menus work as before.
private struct FilesSidebar: View {
    let session: VaultSession
    @Binding var lockFlow: LockFlow?
    @Binding var refactor: RefactorModel?
    var takesFocus = false
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.chrome) private var chrome
    @Environment(\.itemActions) private var itemActions
    @Environment(\.gitState) private var git
    @Environment(\.newItemBinding) private var newItem
    @FocusState private var focused: Bool
    @State private var drops = TreeDropModel(opensFolders: true)

    /// The actions on the selected item, for the File menu while the tree has the focus (⌘⌫ moves it to the trash).
    private var selectionActions: [NoteAction]? {
        let list = NoteActionList(session: session, items: itemActions, lockFlow: $lockFlow, withShortcut: true)
        // The actions work on what is selected, not on the item of the keyboard (which stays on an item that was just
        // taken out of the selection); with nothing selected there are none.
        let actions = list.actions(forSelection: session.selectionTargets)
        return actions.isEmpty ? nil : actions
    }

    var body: some View {
        // The settings that style the tree (docs/14): bold and dimmed folders, the same for every theme.
        let folderStyle = session.folderStyle(appearance.settings)
        VStack(spacing: 0) {
            SelectedFolderReadableStrip(session: session)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(session.rows) { row in
                            treeRow(row, folderStyle: folderStyle)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .top)
                }
                // The space around the rows is the vault itself, down to the end of the column also with a few rows.
                .treeDrop(drops, at: .space, session: session, move: move)
                .treeFileDrop(drops, at: .space, session: session, copy: drop)
                .treeDropFrame(drops, session: session)
                .focusable()
                .focused($focused)
                .focusEffectDisabled()
                .onAppear { if takesFocus { focused = true } }
                .focusedValue(\.treeItemActions, focused ? selectionActions : nil)
                .onKeyPress(characters: ["z"], phases: .down) { press in
                    guard !isRenaming else { return .ignored }
                    // ⌘Z in the tree takes back the last move to the trash, rename or move.
                    guard press.modifiers == .command, let undo = session.latestUndo else { return .ignored }
                    switch undo {
                    case .trash:
                        itemActions.undoTrash()
                    case .refactor:
                        guard session.openNote?.isDirty != true else { return .ignored }
                        Task { try? await session.undoLastRefactor() }
                    }
                    return .handled
                }
                .onKeyPress(.rightArrow) {
                    guard !isRenaming else { return .ignored }
                    session.expandSelection()
                    return .handled
                }
                .onKeyPress(.leftArrow) {
                    guard !isRenaming else { return .ignored }
                    session.collapseSelection()
                    return .handled
                }
                .onKeyPress(keys: [.upArrow]) { press in
                    guard !isRenaming else { return .ignored }
                    return moveSelection(by: -1, extending: press.modifiers.contains(.shift))
                }
                .onKeyPress(keys: [.downArrow]) { press in
                    guard !isRenaming else { return .ignored }
                    return moveSelection(by: 1, extending: press.modifiers.contains(.shift))
                }
                // Esc cancels a selection of several items (or the one that is made).
                .onKeyPress(.escape) {
                    guard !isRenaming, !session.selectedPaths.isEmpty else { return .ignored }
                    session.clearSelection()
                    return .handled
                }
                // The selected row stays in view when the arrows (or a click elsewhere) move the selection.
                .onChange(of: session.selection) { _, path in
                    if let path { proxy.scrollTo(path) }
                }
                // The tree may come on screen with a selection already made (a daily note opened from another
                // section of the sidebar): that row is brought into view too.
                .onAppear {
                    if let path = session.selection { proxy.scrollTo(path) }
                }
            }
            status
        }
        .overlay {
            if session.isLoading {
                ProgressView("Reading vault…")
            } else if session.rows.isEmpty {
                ContentUnavailableView(
                    "No notes yet",
                    icon: .inbox,
                    description: Text("Add Markdown files to this folder and they will show up here."))
            }
        }
    }

    /// The Git mark of a row: the state of a file, or the strongest state below a folder (nil outside a repository).
    private func gitMark(for row: TreeRow) -> GitFileState? {
        guard let snapshot = git?.snapshot else { return nil }
        return row.item.isFolder ? snapshot.mark(forFolder: row.id) : snapshot.mark(forFile: row.id)
    }

    private func treeRow(_ row: TreeRow, folderStyle: TreeFolderStyle) -> some View {
        SidebarRow(
            row: row, isSelected: session.isSelected(row.id),
            boldFolder: folderStyle.isBold(isFolder: row.item.isFolder), dimmed: folderStyle.isDimmed(row.id),
            nameField: nameField(for: row), isLockedFolder: session.isInLockedFolder(row.id),
            isReadable: session.isReadableInProtected(row.item), icon: session.noteIcon(of: row.item),
            hasLocalTasks: row.item.isFolder && session.hasLocalTasks(row.id), gitMark: gitMark(for: row)
        ) {
            let modifiers = NSEvent.modifierFlags
            // The second click of a double-click renames; the first one has selected (and opened) the item already.
            let renames = InlineRenameModel.startsRename(
                clickCount: NSApp.currentEvent.clickCountOfMouseUp,
                extendsSelection: modifiers.extendsSelection)
            if renames {
                itemActions.beginRename(row.id, .tree)
                return
            }
            if modifiers.contains(.command) {
                // ⌘-click adds the item to the selection or takes it out; ⇧-click selects the range.
                session.toggleSelection(row.id)
            } else if modifiers.contains(.shift) {
                session.extendSelection(to: row.id)
            } else if modifiers.contains(.option), row.item.opensInEditor {
                session.open(row.id, inNewTab: true)
            } else {
                choose(row.id)
                if row.item.isFolder, row.isExpandable { session.toggle(row.id) }
            }
            focused = true
        } toggle: {
            session.toggle(row.id)
        }
        .id(row.id)
        .contextMenu { contextMenu(for: row) }
        .modifier(
            TreeRowDrag(
                vault: session.vault.id, path: row.id, title: row.item.treeTitle, icon: session.noteIcon(of: row.item))
        )
        .padding(.bottom, 1).contentShape(Rectangle())  // A drag across the rows is never over the vault in between.
        .treeDropRowMark(drops, path: row.id)
        .treeDrop(drops, at: .row(row.id), session: session, move: move)
        .treeFileDrop(drops, at: .row(row.id), session: session, copy: drop)
    }

    /// The field that takes the place of the name while the row is being renamed.
    private func nameField(for row: TreeRow) -> InlineNameField? {
        guard let model = itemActions.inline.model(for: row.id, at: .tree, in: session) else { return nil }
        return InlineNameField(model: model, actions: itemActions) { focused = true }
    }

    /// While a name is typed, the keys of the tree belong to the field.
    private var isRenaming: Bool { itemActions.inline.editing != nil }

    @ViewBuilder private func contextMenu(for row: TreeRow) -> some View {
        // On an item of a selection of several the menu works on all of them, on any other item only on it.
        if session.isSelected(row.id), session.hasMultipleSelection {
            let list = NoteActionList(session: session, items: itemActions, lockFlow: $lockFlow)
            NoteActionButtons(actions: list.actions(forSelection: session.selectedPaths), place: .contextMenu)
        } else {
            singleContextMenu(for: row)
        }
    }

    @ViewBuilder private func singleContextMenu(for row: TreeRow) -> some View {
        switch row.item.kind {
        case .note:
            Button("Open") { session.open(row.id) }
            Button("Open in New Tab") { session.open(row.id, inNewTab: true) }
            Divider()
        case .attachment:
            Button("Open") { AttachmentOpener.open(row.id, in: session) }
            if row.item.opensInEditor { Button("Open in New Tab") { session.open(row.id, inNewTab: true) } }
            Button("Open in Default App") { AttachmentOpener.openInSystem(row.id, in: session) }
            Button("Show in Finder") { AttachmentOpener.showInFinder(row.id, in: session) }
            PrintFileButton(session: session, path: row.id)
            Divider()
        case .folder:
            Button("New Note…") { newItem?.wrappedValue = session.newItemModel(.note, in: row.id) }
            Button("New Habit…") { newItem?.wrappedValue = session.newItemModel(.habit, in: row.id) }
            Button("New Folder") {
                let name = String(localized: "New Folder")
                Task { await session.createFolder(named: name, in: row.id) }
            }
            Menu("New Diagram") { NewDiagramButtons(session: session, newItem: newItem) { row.id } }
            if !session.templates.isEmpty {
                Menu("New Note from Template") {
                    ForEach(session.templates) { template in
                        Button(template.name) {
                            newItem?.wrappedValue = session.newItemModel(
                                fromTemplate: template.path, inPickedFolder: row.id)
                        }
                    }
                }
            }
            Divider()
        }
        ProtectReadableButton(session: session, path: row.id) { itemActions.fail($0) }
        let list = NoteActionList(session: session, items: itemActions, lockFlow: $lockFlow)
        NoteActionButtons(actions: list.actions(for: row.id), place: .contextMenu)
    }

    /// ↑ and ↓ select the previous or next visible row.
    private func moveSelection(by step: Int, extending: Bool = false) -> KeyPress.Result {
        let rows = session.rows
        guard !rows.isEmpty else { return .ignored }
        if extending {
            session.extendSelection(by: step)
            return .handled
        }
        let current = rows.firstIndex { $0.id == session.selection }
        let next = min(max((current ?? (step > 0 ? -1 : rows.count)) + step, 0), rows.count - 1)
        choose(rows[next].id)
        return .handled
    }

    /// An item of the tree dropped on a folder (or on the vault): the dialog shows what changes.
    private func move(_ items: [DraggedItem], into folder: String) -> Bool {
        // An item of a selection of several takes the whole selection along.
        if let targets = session.dragTargets(for: items.map(\.path)) {
            Task {
                let outcome = await session.moveItems(targets, into: folder)
                if !outcome.failures.isEmpty { itemActions.fail(BulkText.notMoved(outcome.failures)) }
            }
            return true
        }
        guard let item = items.first, let model = session.moveModel(for: item.path, into: folder) else { return false }
        refactor = model
        return true
    }

    /// Files dragged from Finder are copied into the folder (docs/05). The originals stay where they are.
    private func drop(_ urls: [URL], into folder: String) -> Bool {
        !session.importFiles(urls.filter(\.isFileURL), intoFolder: folder).isEmpty
    }

    /// A click selects (a note replaces the one in the tab; ⌘-click and ⇧-click build a selection, see the row). An attachment
    /// is shown in the window, or opened by the system when it has no preview.
    private func choose(_ path: String?) {
        if let path, session.root.item(at: path)?.isAttachment == true {
            AttachmentOpener.open(path, in: session)
            return
        }
        session.select(path)
    }

    @ViewBuilder private var status: some View {
        if session.indexState == .building {
            Label("Indexing…", icon: .sync)
                .font(.caption)
                .foregroundStyle(chrome.muted)
                .padding(6)
        } else if session.scanFailure != nil {
            Label("The vault folder cannot be read.", icon: .alert)
                .font(.caption)
                .foregroundStyle(chrome.muted)
                .padding(6)
        } else if session.watcherFailed {
            Label("Changes on disk are not tracked.", icon: .alert)
                .font(.caption)
                .foregroundStyle(chrome.muted)
                .padding(6)
        }
    }
}

/// One row of the tree, 24 pt: the chevron of a folder, the icon of the kind and the name.
struct SidebarRow: View {
    let row: TreeRow
    let isSelected: Bool
    var boldFolder = false
    var dimmed = false
    /// Shown instead of the name while it is being renamed.
    var nameField: InlineNameField?
    /// A folder whose new notes are locked (docs/16).
    var isLockedFolder = false
    /// A readable file in a protected folder (docs/16).
    var isReadable = false
    var icon: AppIcon?  // Set for a habit, a template and a special folder.
    /// A folder with the role "Tasks only in notes" (docs/07).
    var hasLocalTasks = false
    /// The state of the file in Git, or of the files below the folder (docs/09); nil when unchanged.
    var gitMark: GitFileState?
    let choose: () -> Void
    let toggle: () -> Void
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    /// The color of the dimmed row when the theme sets one (`tree.dimFolder`).
    private var dimColor: Color? { dimmed ? chrome.parts.treeDimFolder : nil }

    /// The chevron and the marks of a dimmed row fade when the row itself is colored by the theme (no row opacity).
    private var fadeOfMarks: Double { dimmed && chrome.parts.treeDimFolder != nil ? 0.55 : 1 }

    private var nameColor: Color { row.item.isFolder ? chrome.parts.treeFolder : chrome.parts.treeFile }

    var body: some View {
        HStack(spacing: 4) {
            if row.item.isFolder {
                Button(action: toggle) {
                    AppIconView(.chevronRight, size: 10)
                        .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                        .frame(width: 14, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(chrome.faint)
                .opacity((row.isExpandable ? 1 : 0.3) * fadeOfMarks)
                .disabled(!row.isExpandable)
                .help(row.isExpanded ? Text("Collapse") : Text("Expand"))
                .accessibilityLabel(row.isExpanded ? Text("Collapse") : Text("Expand"))
            } else {
                Color.clear.frame(width: 14, height: 20)
            }
            AppIconView(icon ?? row.item.treeIcon, size: 13)
                .foregroundStyle(isSelected ? chrome.accentText : (dimColor ?? chrome.parts.treeIcon))
                .frame(width: 15)
            if let nameField {
                nameField
            } else {
                Text(row.item.treeTitle)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if isReadable {
                AppIconView(.unlock, size: 10)
                    .foregroundStyle(chrome.faint)
                    .accessibilityLabel(Text("Not encrypted"))
            }
            if row.item.isFolder && isLockedFolder {
                AppIconView(.lock, size: 10)
                    .foregroundStyle(chrome.faint)
                    .opacity(fadeOfMarks)
                    .accessibilityLabel(Text("Locked folder"))
            }
            if row.item.isFolder && hasLocalTasks {
                AppIconView(.tasksOff, size: 10)
                    .foregroundStyle(chrome.faint)
                    .opacity(fadeOfMarks)
                    .accessibilityLabel(Text("Tasks only in notes"))
            }
            if let gitMark {
                Spacer(minLength: 4)
                GitMarkView(state: gitMark, isFolder: row.item.isFolder)
                    .opacity(fadeOfMarks)
            }
        }
        .chromeFont(12.5, isSelected || boldFolder ? .semibold : .regular)
        .foregroundStyle(isSelected ? chrome.accentText : (dimColor ?? nameColor))
        // A theme that colors the dimmed folders itself (`tree.dimFolder`) gives the color; otherwise the row fades.
        .opacity(dimmed && chrome.parts.treeDimFolder == nil ? 0.55 : 1)
        .padding(.leading, 2 + CGFloat(row.depth) * 13)
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6).fill(isSelected ? chrome.accentSoft : (hovering ? chrome.hover : .clear))
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: choose)
        .onHover { hovering = $0 }
        .accessibilityElement(children: nameField == nil ? .combine : .contain)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, choose)
    }
}
