import AppKit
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
            SidebarHeader(session: session, section: section, pin: pin, unpin: unpin)
            Group {
                switch section {
                case .files:
                    FilesSidebar(session: session, lockFlow: $lockFlow, refactor: $refactor, takesFocus: takesFocus)
                case .favorites: FavoritesSection(session: session)
                case .tasks: TaskViewsSection(session: session)
                case .views: SavedViewsSection(session: session)
                // Another session is another view, so that it counts as a panel that appeared.
                case .tags: TagsSection(session: session, openTag: openTag).id(ObjectIdentifier(session))
                }
            }
            .frame(maxHeight: .infinity)
            SidebarFooter(session: session, model: model)
        }
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .background(chrome.chrome)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Vault"))
    }
}

/// The bottom of the panel under every section: the vault switcher.
private struct SidebarFooter: View {
    let session: VaultSession
    let model: AppModel
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 0) {
            VaultPicker(session: session, model: model)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .overlay(alignment: .top) { chrome.hairline.frame(height: 1) }
    }
}

/// The top of the panel, 44 pt like the top bar. The traffic lights hang over its left end, so the title of a
/// section starts after them; the icons of the files sit at the right end.
private struct SidebarHeader: View {
    let session: VaultSession
    let section: SidebarSection
    let pin: (() -> Void)?
    let unpin: (() -> Void)?
    @Environment(\.chrome) private var chrome
    @AppStorage("sidebarSort") private var sortRaw = TreeSortOrder.nameAscending.rawValue
    @AppStorage("tagsSort") private var tagSortRaw = TagSortOrder.frequency.rawValue
    @AppStorage("favoritesSort") private var favoritesSortRaw = FavoriteOrder.custom.rawValue

    private var sort: TreeSortOrder { TreeSortOrder(rawValue: sortRaw) ?? .nameAscending }

    var body: some View {
        HStack(spacing: 2) {
            // The pin sits apart at the left end, after the traffic lights, with a line between it and the rest.
            pinButton
                .padding(.leading, 30)
            Rectangle().fill(chrome.border).frame(width: 1, height: 16).padding(.horizontal, 6)
            if section == .files {
                Spacer(minLength: 0)
                HeaderIconButton(symbol: "square.and.pencil", label: "New Note", help: "New Note (⌘N)") {
                    Task { await session.createNote(named: String(localized: "Untitled"), in: session.newNoteFolder) }
                }
                HeaderIconButton(symbol: "folder.badge.plus", label: "New Folder") {
                    let name = String(localized: "New Folder")
                    Task { await session.createFolder(named: name, in: session.newNoteFolder) }
                }
                sortMenu
                HeaderIconButton(symbol: "chevron.up.chevron.down", label: "Collapse All") {
                    session.collapseAll()
                }
            } else {
                Text(section.title)
                    .chromeFont(13, .semibold)
                    .foregroundStyle(chrome.text)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if section == .views { NewViewMenu(session: session) }
                if section == .tasks { NewTaskButton(session: session) }
                if section == .tags { tagSortMenu }
                if section == .favorites { favoritesSortMenu }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: WindowChrome.barHeight)
        .background { WindowDragArea() }
        .overlay(alignment: .bottom) { chrome.hairline.frame(height: 1) }
    }

    /// The floating layer docks the panel again; the docked panel hides (unpins) itself.
    @ViewBuilder private var pinButton: some View {
        if let pin {
            HeaderIconButton(
                symbol: "pin", label: "Pin Sidebar", help: "Keep the sidebar next to the note (⌃⌘S)", action: pin)
        } else if let unpin {
            HeaderIconButton(
                symbol: "pin.slash", label: "Unpin Sidebar",
                help: "Hide the sidebar; the ribbon opens it over the note (⌃⌘S)", action: unpin)
        }
    }

    /// The order of the list of tags, kept apart from the order of the files.
    private var tagSortMenu: some View {
        Menu {
            Picker("Sort", selection: $tagSortRaw) {
                Text("Name (A to Z)").tag(TagSortOrder.name.rawValue)
                Text("Frequency (most notes first)").tag(TagSortOrder.frequency.rawValue)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HeaderIcon(symbol: "arrow.up.arrow.down")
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
            Picker("Sort", selection: $favoritesSortRaw) {
                Text("Custom order").tag(FavoriteOrder.custom.rawValue)
                Text("Name (A to Z)").tag(FavoriteOrder.name.rawValue)
                Text("Last modified (newest first)").tag(FavoriteOrder.modified.rawValue)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HeaderIcon(symbol: "arrow.up.arrow.down")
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
            Picker("Sort", selection: $sortRaw) {
                Text("Name (A to Z)").tag(TreeSortOrder.nameAscending.rawValue)
                Text("Name (Z to A)").tag(TreeSortOrder.nameDescending.rawValue)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HeaderIcon(symbol: "arrow.up.arrow.down")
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

/// The compact tree of the vault: icons per kind, a chevron on folders, the active item tinted. Drag and drop,
/// the keyboard and the context menus work as before.
private struct FilesSidebar: View {
    let session: VaultSession
    @Binding var lockFlow: LockFlow?
    @Binding var refactor: RefactorModel?
    var takesFocus = false
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.chrome) private var chrome
    @Environment(\.itemActions) private var itemActions
    @FocusState private var focused: Bool

    /// The actions on the selected item, for the File menu while the tree has the focus (⌘⌫ moves it to the trash).
    private var selectionActions: [NoteAction]? {
        guard let path = session.selection, !path.isEmpty else { return nil }
        let list = NoteActionList(session: session, items: itemActions, lockFlow: $lockFlow, withShortcut: true)
        let actions = list.actions(for: path)
        return actions.isEmpty ? nil : actions
    }

    var body: some View {
        // The options of the theme that style the tree (docs/14): bold and dimmed folders.
        let options = appearance.active(colorScheme, contrast).options
        let boldFolders = options["boldFolders"]?.boolValue ?? false
        let dimmed = Set(options["dimFolders"]?.foldersValue ?? [])
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(session.rows) { row in
                            treeRow(row, boldFolders: boldFolders, dimmed: dimmed)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 8)
                    // The empty space below the rows is the vault itself: files dropped there go to its root.
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .dropDestination(for: DraggedItem.self) { items, _ in move(items, into: "") }
                    .dropDestination(for: URL.self) { urls, _ in drop(urls, into: "") }
                }
                .focusable()
                .focused($focused)
                .focusEffectDisabled()
                .onAppear { if takesFocus { focused = true } }
                .focusedValue(\.treeItemActions, focused ? selectionActions : nil)
                .onKeyPress(characters: ["z"], phases: .down) { press in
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
                    session.expandSelection()
                    return .handled
                }
                .onKeyPress(.leftArrow) {
                    session.collapseSelection()
                    return .handled
                }
                .onKeyPress(.upArrow) { moveSelection(by: -1) }
                .onKeyPress(.downArrow) { moveSelection(by: 1) }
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
            SidebarTrashRow()
            status
        }
        .overlay {
            if session.isLoading {
                ProgressView("Reading vault…")
            } else if session.rows.isEmpty {
                ContentUnavailableView(
                    "No notes yet",
                    systemImage: "tray",
                    description: Text("Add Markdown files to this folder and they will show up here."))
            }
        }
    }

    /// A row is dimmed when its path, or the path of a folder above it, is in the list of the option.
    private static func isDimmed(_ path: String, in dimmed: Set<String>) -> Bool {
        dimmed.contains { $0 == path || path.hasPrefix($0 + "/") }
    }

    private func treeRow(_ row: TreeRow, boldFolders: Bool, dimmed: Set<String>) -> some View {
        SidebarRow(
            row: row, isSelected: session.selection == row.id, boldFolder: boldFolders && row.item.isFolder,
            dimmed: Self.isDimmed(row.id, in: dimmed), isLockedFolder: session.isInLockedFolder(row.id)
        ) {
            choose(row.id)
            if row.item.isFolder, row.isExpandable, !NSEvent.modifierFlags.contains(.command) {
                session.toggle(row.id)
            }
            focused = true
        } toggle: {
            session.toggle(row.id)
        }
        .id(row.id)
        .contextMenu { contextMenu(for: row) }
        .draggable(DraggedItem(path: row.id))
        .dropDestination(for: DraggedItem.self) { items, _ in
            move(items, into: row.item.isFolder ? row.id : VaultPath.parent(of: row.id))
        }
        .dropDestination(for: URL.self) { urls, _ in
            drop(urls, into: row.item.isFolder ? row.id : VaultPath.parent(of: row.id))
        }
    }

    @ViewBuilder private func contextMenu(for row: TreeRow) -> some View {
        switch row.item.kind {
        case .note:
            Button("Open") { session.open(row.id) }
            Button("Open in New Tab") { session.open(row.id, inNewTab: true) }
            Divider()
        case .attachment:
            Button("Open") { AttachmentOpener.open(row.id, in: session) }
            if row.item.isDiagram { Button("Open in New Tab") { session.open(row.id, inNewTab: true) } }
            Button("Open in Default App") { AttachmentOpener.openInSystem(row.id, in: session) }
            Button("Show in Finder") { AttachmentOpener.showInFinder(row.id, in: session) }
            Divider()
        case .folder:
            Menu("New Diagram") { NewDiagramButtons(session: session) { row.id } }
            Divider()
        }
        let list = NoteActionList(session: session, items: itemActions, lockFlow: $lockFlow)
        NoteActionButtons(actions: list.actions(for: row.id), place: .contextMenu)
    }

    /// ↑ and ↓ select the previous or next visible row.
    private func moveSelection(by step: Int) -> KeyPress.Result {
        let rows = session.rows
        guard !rows.isEmpty else { return .ignored }
        let current = rows.firstIndex { $0.id == session.selection }
        let next = min(max((current ?? (step > 0 ? -1 : rows.count)) + step, 0), rows.count - 1)
        choose(rows[next].id)
        return .handled
    }

    /// An item of the tree dropped on a folder (or on the vault): the dialog shows what changes.
    private func move(_ items: [DraggedItem], into folder: String) -> Bool {
        guard let item = items.first, let model = session.moveModel(for: item.path, into: folder) else { return false }
        refactor = model
        return true
    }

    /// Files dragged from Finder are copied into the folder (docs/05). The originals stay where they are.
    private func drop(_ urls: [URL], into folder: String) -> Bool {
        !session.importFiles(urls.filter(\.isFileURL), intoFolder: folder).isEmpty
    }

    /// A click selects (a note replaces the one in the tab); ⌘-click opens a note in a new tab. An attachment
    /// is shown in the window, or opened by the system when it has no preview.
    private func choose(_ path: String?) {
        if NSEvent.modifierFlags.contains(.command) {
            if let path, session.root.item(at: path)?.opensInEditor == true { session.open(path, inNewTab: true) }
            return
        }
        if let path, session.root.item(at: path)?.isAttachment == true {
            AttachmentOpener.open(path, in: session)
            return
        }
        session.select(path)
    }

    @ViewBuilder private var status: some View {
        if session.indexState == .building {
            Label("Indexing…", systemImage: "arrow.triangle.2.circlepath")
                .font(.caption)
                .foregroundStyle(chrome.muted)
                .padding(6)
        } else if session.scanFailure != nil {
            Label("The vault folder cannot be read.", systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(chrome.muted)
                .padding(6)
        } else if session.watcherFailed {
            Label("Changes on disk are not tracked.", systemImage: "exclamationmark.triangle")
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
    /// A folder whose new notes are locked (docs/16).
    var isLockedFolder = false
    let choose: () -> Void
    let toggle: () -> Void
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    static func symbol(for item: TreeItem) -> String {
        switch item.kind {
        case .folder: "folder"
        case .note: item.isLocked ? "lock" : "doc.text"
        case .attachment:
            switch item.attachmentKind {
            case .image: "photo"
            case .pdf: "doc.richtext"
            case .other: item.isDiagram ? "point.3.connected.trianglepath.dotted" : "doc"
            }
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            if row.item.isFolder {
                Button(action: toggle) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                        .frame(width: 14, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(chrome.faint)
                .opacity(row.isExpandable ? 1 : 0.3)
                .disabled(!row.isExpandable)
                .accessibilityLabel(row.isExpanded ? Text("Collapse") : Text("Expand"))
            } else {
                Color.clear.frame(width: 14, height: 20)
            }
            Image(systemName: Self.symbol(for: row.item))
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(isSelected ? chrome.accentText : chrome.muted)
                .frame(width: 15)
            Text(row.item.displayName)
                .lineLimit(1)
                .truncationMode(.tail)
            if row.item.isFolder && isLockedFolder {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(chrome.faint)
                    .accessibilityLabel(Text("Locked folder"))
            }
        }
        .chromeFont(12.5, isSelected || boldFolder ? .semibold : .regular)
        .foregroundStyle(isSelected ? chrome.accentText : chrome.text)
        .opacity(dimmed ? 0.55 : 1)
        .padding(.leading, 2 + CGFloat(row.depth) * 13)
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6).fill(isSelected ? chrome.accentSoft : (hovering ? chrome.hover : .clear))
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: choose)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, choose)
    }
}
