import SharedUI
import SwiftUI
import VaultKit

/// The bar of the note under the tabs (docs/09): the path of the note (no back and forward arrows, ⌘[ and ⌘] and
/// the menu do that), and on the right the password protection of the note and the switch of the view mode.
struct NoteBarView: View {
    static let height: CGFloat = 34

    let session: VaultSession
    @Binding var mode: ViewMode
    @Environment(\.chrome) private var chrome
    @Environment(\.lockFlowBinding) private var lockFlow

    private var showsModes: Bool {
        session.openNote != nil && session.taskView == nil && session.openView == nil
            && session.openAttachmentPath == nil
    }

    var body: some View {
        HStack(spacing: 8) {
            BreadcrumbView(session: session)
                .layoutPriority(-1)
            Spacer(minLength: 8)
            // Only a note has modes: not the tasks, a view, an attachment or an empty tab.
            if showsModes {
                protectionMenu
                ViewModeSwitch(mode: $mode)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: Self.height)
        .background { WindowDragArea() }
        .background(chrome.background)
        .accessibilityElement(children: .contain)
    }

    /// The password protection of the open note (docs/16): a plain note offers "Protect with Password…", a protected
    /// one shows its state and offers to remove the protection.
    @ViewBuilder private var protectionMenu: some View {
        if let path = session.openNotePath, let flow = lockFlow {
            let isProtected = LockedNoteName.isLocked(VaultPath.name(of: path))
            Menu {
                if isProtected {
                    Text("Protected with a password")
                    Text(session.locks.state == .unlocked ? "Unlocked for this session" : "Locked")
                    Divider()
                    Button("Remove Password Protection…") {
                        flow.wrappedValue = .unlockForGood(path: path, isFolder: false)
                    }
                    .disabled(session.locks.state != .unlocked)
                } else {
                    Button("Protect with Password…") { flow.wrappedValue = .lock(path: path, isFolder: false) }
                }
            } label: {
                HeaderIcon(symbol: isProtected ? "lock.fill" : "lock.open")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
            .help(isProtected ? "Password protected note" : "Protect with Password…")
            .accessibilityLabel(Text(isProtected ? "Password protected note" : "Protect with Password…"))
        }
    }
}

/// Editor, Side by Side and Preview as an icon-only segmented control, like the mode switch of the Claude desktop
/// app: a rounded track and the selected segment lifted from it. Every segment has a tooltip with its shortcut.
struct ViewModeSwitch: View {
    @Binding var mode: ViewMode
    @Environment(\.chrome) private var chrome
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered: ViewMode?

    private static let order: [ViewMode] = [.editor, .split, .preview]

    private func help(_ item: ViewMode) -> LocalizedStringKey {
        switch item {
        case .editor: "Editor (⌘E, ⇧⌘E)"
        case .split: "Side by Side (⇧⌘E)"
        case .preview: "Preview (⌘E)"
        }
    }

    var body: some View {
        HStack(spacing: 1) {
            ForEach(Self.order) { item in
                Button {
                    mode = item
                } label: {
                    Image(systemName: item.symbol)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(mode == item ? chrome.text : (hovered == item ? chrome.text : chrome.muted))
                        .frame(width: 30, height: 22)
                        .background {
                            if mode == item {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(chrome.background)
                                    .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? item : (hovered == item ? nil : hovered) }
                .help(help(item))
                .accessibilityLabel(Text(item.title))
                .accessibilityAddTraits(mode == item ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8).fill(chrome.control))
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("View Mode"))
    }
}
