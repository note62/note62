import AppKit
import SharedUI
import SwiftUI

/// The views of tasks with the number of tasks, from the index of the vault (docs/07): Today, Overdue, In
/// Progress, Upcoming, No Date and Done. A click shows the view in the middle column. The "Tasks" section of the
/// ribbon.
struct TaskViewsSection: View {
    let session: VaultSession
    @Environment(\.chrome) private var chrome

    private var counts: TaskViewCounts { session.taskCounts }
    private var shown: TaskViewKind? { session.taskView?.kind }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                row("Today", .today, count: counts.today, marker: .filled(chrome.accent))
                row("Overdue", .overdue, count: counts.overdue, marker: .filled(chrome.danger), alert: true)
                row("In Progress", .inProgress, count: counts.inProgress, marker: .half(chrome.accent))
                row("Upcoming", .upcoming, count: counts.upcoming, marker: .ring(chrome.faint))
                row("No Date", .noDate, count: nil, marker: .ring(chrome.muted))
                row("Done", .done, count: nil, marker: .filled(chrome.faint))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 8)
        }
    }

    private func row(
        _ title: LocalizedStringKey, _ kind: TaskViewKind, count: Int?, marker: Marker, alert: Bool = false
    ) -> some View {
        TaskViewListRow(title: Text(title), count: count, marker: marker, alert: alert, isSelected: shown == kind) {
            session.showTaskView(kind)
        }
    }
}

/// The tags of the open tasks with their counts; a click shows the tasks with that tag. The "Tags" section of the
/// ribbon.
struct TagsSection: View {
    let session: VaultSession
    @Environment(\.chrome) private var chrome

    var body: some View {
        if session.taskTags.isEmpty {
            SidebarEmptyText(
                symbol: "tag", title: "No tags",
                text: "Tags of open tasks, like #home, show up here.")
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(session.taskTags) { tag in
                        TaskViewListRow(
                            title: Text(verbatim: "#\(tag.name)"), count: tag.count, marker: nil, alert: false,
                            isSelected: session.taskView?.kind == .tag(tag.name)
                        ) { session.showTaskView(.tag(tag.name)) }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 8)
            }
        }
    }
}

/// A short explanation in an empty section of the sidebar.
struct SidebarEmptyText: View {
    let symbol: String
    let title: LocalizedStringKey
    let text: LocalizedStringKey
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 20, weight: .light)).foregroundStyle(chrome.faint)
            Text(title).chromeFont(12.5, .semibold).foregroundStyle(chrome.text)
            Text(text).chromeFont(12).foregroundStyle(chrome.muted).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// A row of the views: the marker, the name and the number; selected, it is the soft accent tile of the tree.
private struct TaskViewListRow: View {
    let title: Text
    let count: Int?
    let marker: Marker?
    let alert: Bool
    let isSelected: Bool
    let choose: () -> Void
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            if let marker { marker.frame(width: 15) }
            title.frame(maxWidth: .infinity, alignment: .leading).lineLimit(1)
            if let count {
                Text(verbatim: String(count))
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

/// The 8 pt marker in front of a view: a filled, a half filled or an empty circle.
private enum Marker: View {
    case filled(Color)
    case half(Color)
    case ring(Color)

    var body: some View {
        switch self {
        case .filled(let color):
            Circle().fill(color).frame(width: 7, height: 7)
        case .half(let color):
            Circle()
                .fill(
                    LinearGradient(
                        stops: [.init(color: color, location: 0.5), .init(color: .clear, location: 0.5)],
                        startPoint: .leading, endPoint: .trailing)
                )
                .overlay(Circle().strokeBorder(color, lineWidth: 1.5))
                .frame(width: 7, height: 7)
        case .ring(let color):
            Circle().strokeBorder(color, lineWidth: 1.5).frame(width: 7, height: 7)
        }
    }
}

/// The bottom of the sidebar: the vault switcher (switch between remembered vaults, open a folder, create a vault)
/// and the settings.
struct VaultFooter: View {
    let session: VaultSession
    let model: AppModel
    @Environment(\.openSettings) private var openSettings
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 2) {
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
                    isOn: Binding(get: { session.showsAttachmentFolders }, set: { session.showsAttachmentFolders = $0 })
                )
                Button("Close Vault") { model.closeVault() }
            } label: {
                HStack(spacing: 6) {
                    Text(String(session.vault.name.prefix(1)).uppercased())
                        .chromeFont(10, .semibold)
                        .foregroundStyle(chrome.background)
                        .frame(width: 18, height: 18)
                        .background(RoundedRectangle(cornerRadius: 5).fill(chrome.text))
                    Text(session.vault.name)
                        .chromeFont(12.5, .medium)
                        .foregroundStyle(chrome.text)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(chrome.faint)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28, alignment: .leading)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Vaults"))
            SyncPill(service: session.sync)
            HeaderIconButton(symbol: "gearshape", label: "Settings", help: "Settings… (⌘,)") {
                openSettings()
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .overlay(alignment: .top) { chrome.hairline.frame(height: 1) }
    }
}
