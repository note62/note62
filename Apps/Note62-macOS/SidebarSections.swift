import AppKit
import SharedUI
import SwiftUI
import TasksKit
import ViewsKit

/// The views of tasks with the number of tasks, from the index of the vault (docs/07): Today, By Area, By Priority,
/// Overdue, In Progress, Upcoming, No Date, Postponed and Done, and under them the board and the calendar of tasks. A click
/// shows the view in the middle column. The "Tasks" section of the ribbon.
struct TaskViewsSection: View {
    let session: VaultSession
    @Environment(\.chrome) private var chrome
    @State private var renaming: String?

    private var counts: TaskViewCounts { session.taskCounts }
    private var shown: TaskViewKind? { session.taskView?.kind }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                row("Today", .today, count: counts.today, tint: chrome.accent)
                row("By Area", .byArea, count: counts.byArea, tint: chrome.muted)
                row("By Priority", .byPriority, count: counts.byPriority, tint: chrome.muted)
                row("Overdue", .overdue, count: counts.overdue, tint: chrome.danger, alert: true)
                row("In Progress", .inProgress, count: counts.inProgress, tint: chrome.accent)
                row("Upcoming", .upcoming, count: counts.upcoming, tint: chrome.muted)
                row("No Date", .noDate, count: counts.noDate, tint: chrome.muted)
                row("Postponed", .postponed, count: counts.postponed, tint: chrome.muted)
                row("Done", .done, count: counts.done, tint: chrome.muted)
                chrome.hairline.frame(height: 1).padding(.horizontal, 8).padding(.vertical, 6)
                fixedRow("Kanban", .taskBoard, symbol: .kanban)
                fixedRow("Calendar", .calendar, symbol: .calendar)
                // The saved views over tasks (docs/09); the Views section lists all of them.
                let saved = session.savedTaskViews.filter(\.isReadable)
                if !saved.isEmpty {
                    chrome.hairline.frame(height: 1).padding(.horizontal, 8).padding(.vertical, 6)
                    ForEach(saved) { item in
                        SavedViewRow(
                            session: session, item: item, symbol: item.layout.map(ViewText.symbol(of:)) ?? .views,
                            renaming: $renaming)
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
        }
        .renameViewSheet(session: session, renaming: $renaming)
    }

    private func row(
        _ title: LocalizedStringKey, _ kind: TaskViewKind, count: Int?, tint: Color, alert: Bool = false
    ) -> some View {
        TaskViewListRow(
            title: Text(title), count: count, symbol: TaskViewTitle.symbol(kind), tint: tint, alert: alert,
            isSelected: shown == kind
        ) {
            session.showTaskView(kind)
        }
    }

    private func fixedRow(_ title: LocalizedStringKey, _ kind: NewViewKind, symbol: AppIcon) -> some View {
        TaskViewListRow(
            title: Text(title), count: nil, symbol: symbol, tint: chrome.muted, alert: false,
            isSelected: shown == nil && session.isFixedViewActive(kind)
        ) {
            session.openFixedView(kind)
        }
    }
}

/// The tags of the vault with the number of notes and, where a tag has open tasks, their number: a click searches
/// the notes with the tag, the number of tasks shows the tasks. The "Tags" section of the ribbon.
struct TagsSection: View {
    let session: VaultSession
    /// Shows the notes with a tag (a search of the vault).
    let openTag: (String) -> Void
    @State private var vaultTags: [VaultTag] = []
    @AppStorage("tagsSort") private var sortRaw = TagSortOrder.frequency.rawValue
    @Environment(\.chrome) private var chrome

    private var rows: [TagListRow] {
        TagListing.rows(
            vaultTags: vaultTags, taskTags: session.taskTags,
            order: TagSortOrder(rawValue: sortRaw) ?? .frequency)
    }

    var body: some View {
        // The modifiers sit on a container that stays; the empty text and the list come and go inside it.
        VStack(spacing: 0) { content }
            // The index counts the tags of tasks only while this panel is on screen.
            .onAppear { session.taskTagsDidAppear() }
            .onDisappear { session.taskTagsDidDisappear() }
            .task(id: session.indexRevision) { vaultTags = await session.vaultTags() }
    }

    @ViewBuilder private var content: some View {
        let rows = rows
        if rows.isEmpty {
            SidebarEmptyText(
                symbol: .tag, title: "No tags",
                text: "Tags of notes and tasks, like #home, show up here.")
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(rows) { row in
                        TagListRowView(
                            row: row, search: { openTag(row.name) },
                            showTasks: { session.showTaskView(.tag(row.name)) })
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 8)
            }
        }
    }
}

/// A tag in the list: the name and the number of notes; a tag with open tasks has the number of tasks next to it
/// with the icon of a task, which shows them.
private struct TagListRowView: View {
    let row: TagListRow
    let search: () -> Void
    let showTasks: () -> Void
    @Environment(\.chrome) private var baseChrome

    /// The palette of the state of the row (docs/14): every foreground it draws holds on the tile of the state.
    private var chrome: ChromePalette { baseChrome.inState(hovering: hovering) }
    @State private var hovering = false

    var body: some View { content.stateChrome(chrome) }

    private var content: some View {
        HStack(spacing: 6) {
            Button(action: search) {
                HStack(spacing: 6) {
                    Text(verbatim: "#\(row.name)").lineLimit(1)
                    Spacer(minLength: 0)
                    Text(verbatim: CountText.number(row.noteCount)).chromeFont(11.5).foregroundStyle(chrome.muted)
                        .monospacedDigit()
                }
                .chromeFont(12.5)
                .foregroundStyle(chrome.text)
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "#\(row.name)"))
            if row.openTaskCount > 0 {
                Button(action: showTasks) {
                    HStack(spacing: 3) {
                        AppIconView(.tasks, size: 11.5)
                        Text(verbatim: CountText.number(row.openTaskCount)).chromeFont(11.5).monospacedDigit()
                    }
                    .foregroundStyle(chrome.muted)
                    .padding(.horizontal, 4)
                    .frame(minHeight: 20)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show Open Tasks")
                .accessibilityLabel(Text("Show Open Tasks"))
                .accessibilityValue(Text("\(row.openTaskCount) tasks"))
            }
        }
        .padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? chrome.hover : .clear))
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Show Notes") { search() }
            if row.openTaskCount > 0 { Button("Show Open Tasks") { showTasks() } }
        }
    }
}

/// A short explanation in an empty section of the sidebar.
struct SidebarEmptyText: View {
    let symbol: AppIcon
    let title: LocalizedStringKey
    let text: LocalizedStringKey
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 6) {
            AppIconView(symbol, size: 22).foregroundStyle(chrome.faint)
            Text(title).chromeFont(12.5, .semibold).foregroundStyle(chrome.text)
            Text(text).chromeFont(12).foregroundStyle(chrome.muted).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// A row of the views: the icon, the name and the number; selected, it is the soft accent tile of the tree.
private struct TaskViewListRow: View {
    let title: Text
    let count: Int?
    let symbol: AppIcon?
    let tint: Color
    let alert: Bool
    let isSelected: Bool
    let choose: () -> Void
    @Environment(\.chrome) private var baseChrome

    /// The palette of the state of the row (docs/14): every foreground it draws holds on the tile of the state.
    private var chrome: ChromePalette { baseChrome.inState(selected: isSelected, hovering: hovering) }
    @State private var hovering = false

    var body: some View { content.stateChrome(chrome) }

    private var content: some View {
        HStack(spacing: 8) {
            if let symbol {
                AppIconView(symbol, size: 13)
                    .foregroundStyle(isSelected ? chrome.accentText : tint)
                    .frame(width: 16)
                    .accessibilityHidden(true)
            }
            title.frame(maxWidth: .infinity, alignment: .leading).lineLimit(1)
            if let count {
                Text(verbatim: CountText.number(count))
                    .chromeFont(11.5, alert && count > 0 ? .semibold : .regular)
                    .foregroundStyle(alert && count > 0 ? chrome.dangerText : chrome.muted)
                    .monospacedDigit()
            }
        }
        .chromeFont(12.5, isSelected ? .semibold : .regular)
        .foregroundStyle(isSelected ? chrome.accentText : chrome.text)
        .padding(.leading, 8)
        .padding(.trailing, 8)
        .frame(height: 24)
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

/// The vault switcher at the bottom of the sidebar: switch between remembered vaults, open a folder, create a vault.
struct VaultPicker: View {
    let session: VaultSession
    let model: AppModel
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    var body: some View {
        Menu {
            ForEach(model.recents) { recent in
                Button {
                    Task { await model.open(recent: recent) }
                } label: {
                    if recent.id == session.vault.id {
                        Label(recent.name, icon: .check)
                    } else {
                        Text(recent.name)
                    }
                }
            }
            if !model.recents.isEmpty { Divider() }
            Button("Open Vault…") { VaultActions.openExistingFolder(in: model) }
            Button("New Vault…") { VaultActions.createNewVault(in: model) }
            Divider()
            Toggle(
                "Show Attachment Folders",
                isOn: Binding(get: { session.showsAttachmentFolders }, set: { session.showsAttachmentFolders = $0 }))
            Button("Close Vault") { model.closeVault() }
        } label: {
            SidebarFooterRow(icon: .vault, hovering: hovering) {
                Text(verbatim: session.vault.name)
                    .chromeFont(12.5, .medium)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } trailing: {
                AppIconView(.chevronsUpDown, size: 10)
                    .foregroundStyle(chrome.faint)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        // Only the height is fixed: the row fills the width of the sidebar and a long name is cut off, the arrows
        // stay at the right end.
        .fixedSize(horizontal: false, vertical: true)
        .onHover { hovering = $0 }
        .accessibilityLabel(Text("Vaults"))
    }
}

/// A row of the footer of the sidebar (the trash and the vault switcher): the icon in a column of its own, the title
/// and, at the right end, an optional mark. Both rows share it, so that the icons stand one above the other and the
/// highlight under the pointer is the same.
struct SidebarFooterRow<Title: View, Trailing: View>: View {
    let icon: AppIcon
    let hovering: Bool
    @ViewBuilder let title: Title
    @ViewBuilder let trailing: Trailing
    @Environment(\.chrome) private var baseChrome

    /// The palette of the state of the row (docs/14): every foreground it draws holds on the tile of the state.
    private var chrome: ChromePalette { baseChrome.inState(hovering: hovering) }

    var body: some View { content.stateChrome(chrome) }

    private var content: some View {
        HStack(spacing: 6) {
            AppIconView(icon, size: 13)
                .foregroundStyle(chrome.muted)
                .frame(width: 16)
                .accessibilityHidden(true)
            title.foregroundStyle(chrome.text)
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? chrome.hover : .clear))
        .contentShape(Rectangle())
    }
}
