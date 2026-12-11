import AppKit
import SharedUI
import SwiftUI

/// Left panel: vault menu and the tree of folders and notes.
struct SidebarView: View {
    let session: VaultSession
    let model: AppModel

    var body: some View {
        List(session.rows, selection: Binding(get: { session.selection }, set: { choose($0) })) { row in
            SidebarRow(row: row) { session.toggle(row.id) }
                .contextMenu {
                    if row.item.kind == .note {
                        Button("Open") { session.open(row.id) }
                        Button("Open in New Tab") { session.open(row.id, inNewTab: true) }
                    }
                }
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
        .safeAreaInset(edge: .top, spacing: 0) { VaultMenu(session: session, model: model) }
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

    /// A click selects (a note replaces the one in the tab); ⌘-click opens a note in a new tab.
    private func choose(_ path: String?) {
        if NSEvent.modifierFlags.contains(.command) {
            if let path, session.root.item(at: path)?.kind == .note { session.open(path, inNewTab: true) }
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
    let toggle: () -> Void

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
                Text(row.item.displayName).lineLimit(1)
            } icon: {
                Image(systemName: row.item.isFolder ? "folder" : "doc.text")
            }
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
