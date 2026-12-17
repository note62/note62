import SharedUI
import SwiftUI
import ThemeKit

/// The "Views" section of the sidebar: the saved views (docs/18) as compact rows like the lists of tasks; the open
/// one is a soft accent tile. The "+" of the header (`NewViewMenu`) makes a new view.
struct SavedViewsSection: View {
    let session: VaultSession
    @State private var renaming: String?

    var body: some View {
        if session.savedViews.isEmpty {
            SidebarEmptyText(
                symbol: .views, title: "No saved views",
                text: "A view shows notes or tasks as a table, a board or a calendar. Create one with +.")
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(session.savedViews) { item in
                        SavedViewRow(session: session, item: item, symbol: .views, renaming: $renaming)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 8)
            }
            .renameViewSheet(session: session, renaming: $renaming)
        }
    }
}

private struct ViewName: Identifiable {
    let name: String
    var id: String { name }
}

extension View {
    /// The sheet that renames the saved view named in `renaming` (set by the "Rename…" of a row).
    func renameViewSheet(session: VaultSession, renaming: Binding<String?>) -> some View {
        let item = Binding(
            get: { renaming.wrappedValue.map(ViewName.init) }, set: { renaming.wrappedValue = $0?.name })
        return sheet(item: item) { RenameViewSheet(session: session, name: $0.name) }
    }
}

/// The "+" of the header in the views section: a menu of the kinds of a new view.
struct NewViewMenu: View {
    let session: VaultSession

    var body: some View {
        Menu {
            ForEach(NewViewKind.allCases, id: \.self) { kind in
                Button {
                    session.openNewView(kind)
                } label: {
                    Label(ViewTypeName.name(of: kind), icon: ViewText.symbol(of: kind))
                }
            }
        } label: {
            HeaderIcon(symbol: .add)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("New View")
        .accessibilityLabel(Text("New View"))
    }
}

/// A saved view as a row of the sidebar: its click, context menu and deletion are the same in the Views section and
/// in the Tasks section; only the icon differs.
struct SavedViewRow: View {
    let session: VaultSession
    let item: SavedViewItem
    let symbol: AppIcon
    @Binding var renaming: String?
    @Environment(\.chrome) private var baseChrome

    /// The palette of the state of the row (docs/14): every foreground it draws holds on the tile of the state.
    private var chrome: ChromePalette { baseChrome.inState(selected: isOpen, hovering: hovering) }
    @State private var hovering = false
    @State private var confirmingDelete = false
    @State private var deleteFailure: String?

    private var isOpen: Bool { session.openView?.name == item.name }

    var body: some View { content.stateChrome(chrome) }

    private var content: some View {
        HStack(spacing: 8) {
            AppIconView(item.isReadable ? symbol : .alert, size: 13)
                .foregroundStyle(item.isReadable ? chrome.muted : chrome.dangerText)
                .frame(width: 15)
            Text(item.name).lineLimit(1).truncationMode(.tail)
        }
        .chromeFont(12.5, isOpen ? .semibold : .regular)
        .foregroundStyle(isOpen ? chrome.accentText : chrome.text)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6).fill(isOpen ? chrome.accentSoft : (hovering ? chrome.hover : .clear))
        )
        .contentShape(Rectangle())
        .onTapGesture { if item.isReadable { session.openSavedView(item.name) } }
        .onHover { hovering = $0 }
        .help(item.isReadable ? Text(item.name) : Text("This view cannot be read by this version of Note62."))
        .contextMenu {
            Button("Rename…") { renaming = item.name }.disabled(!item.isReadable)
            Button("Delete View", role: .destructive) { confirmingDelete = true }
        }
        .confirmationDialog("Delete the view “\(item.name)”?", isPresented: $confirmingDelete) {
            Button("Delete View", role: .destructive) { delete() }
        } message: {
            Text("The file of the view is removed from the vault and from the devices it is synchronized with.")
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default) { if item.isReadable { session.openSavedView(item.name) } }
        .accessibilityAction(named: Text("Rename…")) { if item.isReadable { renaming = item.name } }
        .accessibilityAction(named: Text("Delete View")) { confirmingDelete = true }
        .alert(
            "The view was not deleted",
            isPresented: Binding(get: { deleteFailure != nil }, set: { if !$0 { deleteFailure = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteFailure ?? "")
        }
    }

    private func delete() {
        do {
            try session.deleteSavedView(item.name)
        } catch {
            deleteFailure = ViewText.message(error)
        }
    }
}
