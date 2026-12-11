import AppKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// Left panel: vault menu and the tree of folders and notes.
struct SidebarView: View {
    let session: VaultSession
    let model: AppModel
    @Binding var lockFlow: LockFlow?
    @Binding var refactor: RefactorModel?
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        // The options of the theme that style the tree (docs/14): bold and dimmed folders.
        let options = appearance.active(colorScheme, contrast).options
        let boldFolders = options["boldFolders"]?.boolValue ?? false
        let dimmed = Set(options["dimFolders"]?.foldersValue ?? [])
        List(session.rows, selection: Binding(get: { session.selection }, set: { choose($0) })) { row in
            SidebarRow(row: row, boldFolder: boldFolders && row.item.isFolder, dimmed: dimmed.contains(row.id)) {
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
        .dropDestination(for: DraggedItem.self) { items, _ in move(items, into: "") }
        .dropDestination(for: URL.self) { urls, _ in drop(urls, into: "") }
        .onKeyPress(characters: ["z"], phases: .down) { press in
            // ⌘Z in the tree takes back the last rename or move.
            guard press.modifiers == .command, session.lastRefactor != nil, session.openNote?.isDirty != true else {
                return .ignored
            }
            Task { try? await session.undoLastRefactor() }
            return .handled
        }
        .listStyle(.sidebar)
        .onKeyPress(.rightArrow) {
            session.expandSelection()
            return .handled
        }
        .onKeyPress(.leftArrow) {
            session.collapseSelection()
            return .handled
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                VaultMenu(session: session, model: model)
                SavedViewsSection(session: session)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { status }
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

    @ViewBuilder private func renameAndMove(_ row: TreeRow) -> some View {
        Button("Rename…") { refactor = session.renameModel(for: row.id) }
        Button("Move…") { refactor = session.moveChooser(for: row.id) }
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
                .foregroundStyle(.secondary)
                .padding(8)
        } else if session.scanFailure != nil {
            Label("The vault folder cannot be read.", systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(8)
        } else if session.watcherFailed {
            Label("Changes on disk are not tracked.", systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(8)
        }
    }
}

private struct SidebarRow: View {
    let row: TreeRow
    var boldFolder = false
    var dimmed = false
    let toggle: () -> Void

    static func symbol(for item: TreeItem) -> String {
        switch item.kind {
        case .folder: "folder"
        case .note: item.isLocked ? "lock.fill" : "doc.text"
        case .attachment:
            switch item.attachmentKind {
            case .image: "photo"
            case .pdf: "doc.richtext"
            case .other: "doc"
            }
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Color.clear.frame(width: CGFloat(row.depth) * 14, height: 1)
            if row.isExpandable {
                Button(action: toggle) {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                        .frame(width: 12, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(row.isExpanded ? Text("Collapse") : Text("Expand"))
            } else {
                Color.clear.frame(width: 12, height: 1)
            }
            Label {
                Text(row.item.displayName).lineLimit(1).fontWeight(boldFolder ? .semibold : nil)
            } icon: {
                Image(systemName: Self.symbol(for: row.item))
            }
            .opacity(dimmed ? 0.55 : 1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The vault menu: switch between remembered vaults, open a folder, create a vault.
private struct VaultMenu: View {
    let session: VaultSession
    let model: AppModel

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
            HStack {
                Image(systemName: "externaldrive")
                Text(session.vault.name).fontWeight(.medium).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .accessibilityLabel(Text("Vaults"))
    }
}
