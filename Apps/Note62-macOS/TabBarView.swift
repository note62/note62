import SharedUI
import SwiftUI

/// The tabs above the editor (docs/09): the note of every tab. The active tab is a white tile with a rounded top
/// edge and the accent dot, the others are plain text on the grey strip. A click activates a tab, the x closes it,
/// + opens an empty one.
struct TabBarView: View {
    static let height: CGFloat = 38

    let session: VaultSession
    @Environment(\.chrome) private var chrome

    private var tabs: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(session.tabs) { tab in
                TabItemView(
                    tab: tab, isActive: tab.id == session.activeTabID,
                    activate: { session.activateTab(tab.id) },
                    close: { session.closeTab(tab.id) },
                    closeOthers: { session.closeOtherTabs(keeping: tab.id) },
                    canCloseOthers: session.tabs.count > 1
                )
                .id(tab.id)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
    }

    /// Brings the active tab into view (after the layout of the new tabs, hence the extra turn).
    private func reveal(in proxy: ScrollViewProxy) {
        guard let id = session.activeTabID else { return }
        Task { @MainActor in proxy.scrollTo(id) }
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 0) {
            // The tabs scroll when they do not fit; the active tab is always brought into view.
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) { tabs }
                    .onAppear { reveal(in: proxy) }
                    .onChange(of: session.activeTabID) { reveal(in: proxy) }
                    .onChange(of: session.tabs.count) { reveal(in: proxy) }
            }
            Button {
                session.newTab()
            } label: {
                Image(systemName: "plus")
                    .chromeFont(12, .medium)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(chrome.muted)
            .padding(.trailing, 10)
            .padding(.bottom, 4)
            .help("New tab (⌘T)")
            .accessibilityLabel(Text("New Tab"))
        }
        .frame(height: Self.height)
        .background(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                chrome.chrome.opacity(0.5).background(chrome.background)
                chrome.hairline.frame(height: 1)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Tabs"))
    }
}

private struct TabItemView: View {
    let tab: NoteTab
    let isActive: Bool
    let activate: () -> Void
    let close: () -> Void
    let closeOthers: () -> Void
    let canCloseOthers: Bool
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    /// The title and the icon of a tab that shows a view: a view of tasks has its localized name, a saved view its own.
    private var viewTitle: (name: String, symbol: String)? {
        switch tab.view {
        case .tasks(let kind): (TaskViewTitle.string(kind), TaskViewTitle.symbol(kind))
        case .saved(let name): (name, "tablecells")
        case .draft: (String(localized: "New View"), "tablecells")
        case nil: nil
        }
    }

    private var title: String {
        if let viewTitle { return Self.shortened(viewTitle.name) }
        guard let path = tab.path else { return String(localized: "New Tab") }
        return Self.shortened(LockedNoteName.stem(URL(fileURLWithPath: path).lastPathComponent))
    }

    /// A long title loses the middle, so that a tab is as wide as its title (up to 24 characters).
    static func shortened(_ title: String, limit: Int = 24) -> String {
        guard title.count > limit else { return title }
        let head = (limit - 1) / 2 + (limit - 1) % 2
        let tail = limit - 1 - head
        return title.prefix(head) + "…" + title.suffix(tail)
    }

    var body: some View {
        HStack(spacing: 8) {
            if isActive {
                Circle().fill(chrome.accent).frame(width: 6, height: 6).accessibilityHidden(true)
            }
            if let viewTitle {
                Image(systemName: viewTitle.symbol).chromeFont(11).accessibilityHidden(true)
            }
            Text(title)
                .lineLimit(1)
                .fixedSize()
            Button(action: close) {
                Image(systemName: "xmark")
                    .chromeFont(9, .semibold)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(chrome.muted)
            .opacity(isActive || hovering ? 1 : 0)
            .help("Close tab (⌘W)")
            .accessibilityLabel(Text("Close Tab"))
        }
        .chromeFont(12.5, isActive ? .semibold : .regular)
        .foregroundStyle(isActive ? chrome.text : chrome.muted)
        .padding(.horizontal, 12)
        .frame(height: 31)
        .background {
            if isActive {
                UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8)
                    .fill(chrome.background)
                    .overlay(
                        UnevenRoundedRectangle(topLeadingRadius: 8, topTrailingRadius: 8)
                            .strokeBorder(chrome.border, lineWidth: 1)
                            .mask(alignment: .top) { Rectangle().frame(height: 30) })
            } else if hovering {
                RoundedRectangle(cornerRadius: 7).fill(chrome.hover)
            }
        }
        // The active tab covers the line of the strip under it.
        .padding(.bottom, isActive ? -1 : 0)
        .contentShape(Rectangle())
        .onTapGesture(perform: activate)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Close Tab", action: close)
            Button("Close Other Tabs", action: closeOthers).disabled(!canCloseOthers)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, activate)
    }
}
