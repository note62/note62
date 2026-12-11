import AppKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// Left panel (docs/09): the vault switcher, the task views with their counts, the tree of notes and the button for
/// a new note. Drawn by hand instead of a `List`, so that the rows look like the design (the selection is a soft
/// accent tile with a dot, not the system highlight); the keyboard (arrows) works as in a list.
struct SidebarView: View {
    let session: VaultSession
    let model: AppModel
    let width: CGFloat
    @Binding var lockFlow: LockFlow?
    @Binding var refactor: RefactorModel?
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.chrome) private var chrome
    @FocusState private var focused: Bool

    var body: some View {
        // The options of the theme that style the tree (docs/14): bold and dimmed folders.
        let options = appearance.active(colorScheme, contrast).options
        let boldFolders = options["boldFolders"]?.boolValue ?? false
        let dimmed = Set(options["dimFolders"]?.foldersValue ?? [])
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        VaultMenu(session: session, model: model)
                        TaskViewsSection(session: session)
                        SavedViewsSection(session: session)
                        VStack(alignment: .leading, spacing: 0) {
                            SectionHeader(title: "Notes")
                            ForEach(session.rows) { row in
                                treeRow(row, boldFolders: boldFolders, dimmed: dimmed)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 14)
                    .dropDestination(for: DraggedItem.self) { items, _ in move(items, into: "") }
                    .dropDestination(for: URL.self) { urls, _ in drop(urls, into: "") }
                }
                .focusable()
                .focused($focused)
                .focusEffectDisabled()
                .onKeyPress(characters: ["z"], phases: .down) { press in
                    // ⌘Z in the tree takes back the last rename or move.
                    guard press.modifiers == .command, session.lastRefactor != nil, session.openNote?.isDirty != true
                    else { return .ignored }
                    Task { try? await session.undoLastRefactor() }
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
            }
            status
            NewNoteButton {
                Task { await session.createNote(named: String(localized: "Untitled"), in: session.newNoteFolder) }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 14)
        }
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .background(chrome.chrome)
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
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Vault"))
    }

    private func treeRow(_ row: TreeRow, boldFolders: Bool, dimmed: Set<String>) -> some View {
        SidebarRow(
            row: row, isSelected: session.selection == row.id, boldFolder: boldFolders && row.item.isFolder,
            dimmed: dimmed.contains(row.id)
        ) {
            choose(row.id)
            if row.item.isFolder, row.isExpandable, !NSEvent.modifierFlags.contains(.command) {
                session.toggle(row.id)
            }
            focused = true
        } toggle: {
            session.toggle(row.id)
        }
        .contextMenu {
            switch row.item.kind {
            case .note:
                Button("Open") { session.open(row.id) }
                Button("Open in New Tab") { session.open(row.id, inNewTab: true) }
                Divider()
                renameAndMove(row)
                Divider()
                if row.item.isLocked {
                    Button("Unlock Permanently…") { lockFlow = .unlockForGood(path: row.id, isFolder: false) }
                        .disabled(session.locks.state != .unlocked)
                } else {
                    Button("Lock…") { lockFlow = .lock(path: row.id, isFolder: false) }
                }
            case .attachment:
                Button("Open") { AttachmentOpener.open(row.id, in: session) }
                Button("Open in Default App") { AttachmentOpener.openInSystem(row.id, in: session) }
                Button("Show in Finder") { AttachmentOpener.showInFinder(row.id, in: session) }
                Divider()
                renameAndMove(row)
            case .folder:
                renameAndMove(row)
                Divider()
                Button("Lock Folder…") { lockFlow = .lock(path: row.id, isFolder: true) }
                Button("Unlock Folder Permanently…") { lockFlow = .unlockForGood(path: row.id, isFolder: true) }
                    .disabled(session.locks.state != .unlocked)
            }
        }
        .draggable(DraggedItem(path: row.id))
        .dropDestination(for: DraggedItem.self) { items, _ in
            move(items, into: row.item.isFolder ? row.id : VaultPath.parent(of: row.id))
        }
        .dropDestination(for: URL.self) { urls, _ in
            drop(urls, into: row.item.isFolder ? row.id : VaultPath.parent(of: row.id))
        }
    }

    @ViewBuilder private func renameAndMove(_ row: TreeRow) -> some View {
        Button("Rename…") { refactor = session.renameModel(for: row.id) }
        Button("Move…") { refactor = session.moveChooser(for: row.id) }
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
            if let path, session.root.item(at: path)?.kind == .note { session.open(path, inNewTab: true) }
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
                .padding(8)
        } else if session.scanFailure != nil {
            Label("The vault folder cannot be read.", systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(chrome.muted)
                .padding(8)
        } else if session.watcherFailed {
            Label("Changes on disk are not tracked.", systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(chrome.muted)
                .padding(8)
        }
    }
}

/// "VIEWS" and "NOTES": small capitals above a group of rows.
private struct SectionHeader: View {
    let title: LocalizedStringKey
    @Environment(\.chrome) private var chrome

    var body: some View {
        Text(title)
            .chromeFont(11, .semibold)
            .tracking(0.66)
            .textCase(.uppercase)
            .foregroundStyle(chrome.muted)
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The views of tasks with the number of tasks, from the index of the vault (docs/07): Today, Overdue, In
/// Progress, Upcoming, No Date, Done and the tags of the open tasks. A click shows the view in the middle column.
private struct TaskViewsSection: View {
    let session: VaultSession
    @Environment(\.chrome) private var chrome
    @AppStorage("tagViewsExpanded") private var tagsExpanded = true

    private var counts: TaskViewCounts { session.taskCounts }
    private var shown: TaskViewKind? { session.taskView?.kind }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: "Views")
            row("Today", .today, count: counts.today, marker: .filled(chrome.accent))
            row("Overdue", .overdue, count: counts.overdue, marker: .filled(chrome.danger), alert: true)
            row("In Progress", .inProgress, count: counts.inProgress, marker: .half(chrome.accent))
            row("Upcoming", .upcoming, count: counts.upcoming, marker: .ring(chrome.faint))
            row("No Date", .noDate, count: nil, marker: .ring(chrome.muted))
            row("Done", .done, count: nil, marker: .filled(chrome.faint))
            if !session.taskTags.isEmpty { tags }
        }
    }

    /// "By Tag": the tags of the open tasks, a click shows the tasks with that tag.
    @ViewBuilder private var tags: some View {
        Button {
            tagsExpanded.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: tagsExpanded ? "chevron.down" : "chevron.right")
                    .chromeFont(9, .semibold)
                    .frame(width: 8)
                Text("By Tag").frame(maxWidth: .infinity, alignment: .leading)
            }
            .chromeFont(13)
            .foregroundStyle(chrome.text)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("By Tag"))
        .accessibilityValue(tagsExpanded ? Text("Expanded") : Text("Collapsed"))
        if tagsExpanded {
            ForEach(session.taskTags) { tag in
                TaskViewListRow(
                    title: Text(verbatim: "#\(tag.name)"), count: tag.count, marker: nil, alert: false,
                    isSelected: shown == .tag(tag.name), indent: 18
                ) { session.showTaskView(.tag(tag.name)) }
            }
        }
    }

    private func row(
        _ title: LocalizedStringKey, _ kind: TaskViewKind, count: Int?, marker: Marker, alert: Bool = false
    ) -> some View {
        TaskViewListRow(
            title: Text(title), count: count, marker: marker, alert: alert, isSelected: shown == kind, indent: 0
        ) { session.showTaskView(kind) }
    }
}

/// A row of the views: the marker, the name and the number; selected, it is the soft accent tile of the tree.
private struct TaskViewListRow: View {
    let title: Text
    let count: Int?
    let marker: Marker?
    let alert: Bool
    let isSelected: Bool
    let indent: CGFloat
    let choose: () -> Void
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            if let marker { marker }
            title.frame(maxWidth: .infinity, alignment: .leading).lineLimit(1)
            if let count {
                Text(verbatim: String(count))
                    .chromeFont(12, alert && count > 0 ? .semibold : .regular)
                    .foregroundStyle(alert && count > 0 ? chrome.dangerText : chrome.muted)
                    .monospacedDigit()
            }
        }
        .chromeFont(13, isSelected ? .semibold : .regular)
        .foregroundStyle(isSelected ? chrome.accentText : chrome.text)
        .padding(.leading, 10 + indent)
        .padding(.trailing, 10)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: 7).fill(isSelected ? chrome.accentSoft : (hovering ? chrome.hover : .clear))
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: choose)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, choose)
    }
}

/// The 8 pt marker in front of a view: a filled, a half filled or an empty circle.
private enum Marker: View {
    case filled(Color)
    case half(Color)
    case ring(Color)

    var body: some View {
        switch self {
        case .filled(let color):
            Circle().fill(color).frame(width: 8, height: 8)
        case .half(let color):
            Circle()
                .fill(
                    LinearGradient(
                        stops: [.init(color: color, location: 0.5), .init(color: .clear, location: 0.5)],
                        startPoint: .leading, endPoint: .trailing)
                )
                .overlay(Circle().strokeBorder(color, lineWidth: 2))
                .frame(width: 8, height: 8)
        case .ring(let color):
            Circle().strokeBorder(color, lineWidth: 2).frame(width: 8, height: 8)
        }
    }
}

private struct SidebarRow: View {
    let row: TreeRow
    let isSelected: Bool
    var boldFolder = false
    var dimmed = false
    let choose: () -> Void
    let toggle: () -> Void
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    static func symbol(for item: TreeItem) -> String? {
        switch item.kind {
        case .folder: nil
        case .note: item.isLocked ? "lock.fill" : nil
        case .attachment:
            switch item.attachmentKind {
            case .image: "photo"
            case .pdf: "doc.richtext"
            case .other: "doc"
            }
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            if row.item.isFolder {
                Button(action: toggle) {
                    Image(systemName: row.isExpanded ? "chevron.down" : "chevron.right")
                        .chromeFont(9, .semibold)
                        .frame(width: 12, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(chrome.muted)
                .opacity(row.isExpandable ? 1 : 0.35)
                .disabled(!row.isExpandable)
                .accessibilityLabel(row.isExpanded ? Text("Collapse") : Text("Expand"))
            } else if isSelected {
                Circle().fill(chrome.accent).frame(width: 7, height: 7)
            }
            if let symbol = Self.symbol(for: row.item) {
                Image(systemName: symbol).chromeFont(11).foregroundStyle(chrome.muted)
            }
            Text(row.item.displayName)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .chromeFont(13, isSelected || boldFolder ? .semibold : .regular)
        .foregroundStyle(isSelected ? chrome.accentText : chrome.text)
        .opacity(dimmed ? 0.55 : 1)
        .padding(.leading, 10 + CGFloat(row.depth) * 18)
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7).fill(isSelected ? chrome.accentSoft : (hovering ? chrome.hover : .clear))
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: choose)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, choose)
    }
}

/// "New Note ⌘N" at the bottom of the panel.
private struct NewNoteButton: View {
    let action: () -> Void
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "plus").chromeFont(13, .medium)
                Text("New Note")
                Spacer(minLength: 0)
                Text(verbatim: "⌘N").chromeFont(11.5).foregroundStyle(chrome.muted)
            }
            .chromeFont(13)
            .foregroundStyle(chrome.text.opacity(0.8))
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7).fill(hovering ? chrome.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("New Note (⌘N)")
    }
}

/// The vault switcher: switch between remembered vaults, open a folder, create a vault.
private struct VaultMenu: View {
    let session: VaultSession
    let model: AppModel
    @Environment(\.chrome) private var chrome

    var body: some View {
        Menu {
            ForEach(model.recents) { recent in
                Button {
                    Task { await model.open(recent: recent) }
                } label: {
                    if recent.id == session.vault.id {
                        Label(recent.name, systemImage: "checkmark")
                    } else {
                        Text(recent.name)
                    }
                }
            }
            if !model.recents.isEmpty { Divider() }
            Button("Open Folder…") { VaultActions.openExistingFolder(in: model) }
            Button("New Vault…") { VaultActions.createNewVault(in: model) }
            Divider()
            Toggle(
                "Show Attachment Folders",
                isOn: Binding(get: { session.showsAttachmentFolders }, set: { session.showsAttachmentFolders = $0 }))
            Button("Close Vault") { model.closeVault() }
        } label: {
            HStack(spacing: 10) {
                Text(String(session.vault.name.prefix(1)).uppercased())
                    .chromeFont(11)
                    .foregroundStyle(chrome.background)
                    .frame(width: 22, height: 22)
                    .background(RoundedRectangle(cornerRadius: 6).fill(chrome.text))
                Text(session.vault.name)
                    .chromeFont(13, .semibold)
                    .foregroundStyle(chrome.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").chromeFont(10, .semibold).foregroundStyle(
                    chrome.muted)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 38, maxHeight: 38, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9).fill(chrome.background))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(chrome.border))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .accessibilityLabel(Text("Vaults"))
    }
}
