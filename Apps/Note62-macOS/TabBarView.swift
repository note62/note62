import SharedUI
import SwiftUI

/// The tabs above the editor (docs/09): the note of every tab, the active one marked with the accent dot.
/// A click activates a tab, the x closes it, + opens an empty one.
struct TabBarView: View {
    let session: VaultSession

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(session.tabs) { tab in
                        TabItemView(
                            tab: tab, isActive: tab.id == session.activeTabID,
                            activate: { session.activateTab(tab.id) },
                            close: { session.closeTab(tab.id) },
                            closeOthers: { session.closeOtherTabs(keeping: tab.id) },
                            canCloseOthers: session.tabs.count > 1)
                    }
                }
                .padding(.horizontal, 6)
            }
            Divider().frame(height: 18)
            Button {
                session.newTab()
            } label: {
                Image(systemName: "plus")
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("New tab (⌘T)")
            .accessibilityLabel(Text("New Tab"))
        }
        .frame(height: 32)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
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
    @State private var hovering = false

    private var title: String {
        guard let path = tab.path else { return String(localized: "New Tab") }
        return URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(isActive ? Color.accentColor : .clear)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
                .fontWeight(isActive ? .medium : .regular)
                .foregroundStyle(isActive ? .primary : .secondary)
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(isActive || hovering ? 1 : 0)
            .help("Close tab (⌘W)")
            .accessibilityLabel(Text("Close Tab"))
        }
        .padding(.horizontal, 10)
        .frame(minWidth: 90, maxWidth: 200, minHeight: 26)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isActive ? Color.primary.opacity(0.10) : (hovering ? Color.primary.opacity(0.05) : .clear))
        )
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
