import SharedUI
import SwiftUI

/// The "Views" section of the ribbon: the saved views (docs/18) as compact rows like the tree; the open view is a
/// soft accent tile. The menu for a new view is in the header of the sidebar (`NewViewMenu`).
struct SavedViewsSection: View {
    let session: VaultSession

    var body: some View {
        if session.savedViews.isEmpty {
            SidebarEmptyText(
                symbol: "rectangle.split.3x1", title: "No saved views",
                text: "A view shows notes or tasks as a table, a board or a calendar. Create one with +.")
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(session.savedViews) { item in
                        SavedViewRow(session: session, item: item)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 8)
            }
        }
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
                    Label(ViewText.title(of: kind), systemImage: ViewText.symbol(of: kind))
                }
            }
        } label: {
            HeaderIcon(symbol: "plus")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .help("New View")
        .accessibilityLabel(Text("New View"))
    }
}

private struct SavedViewRow: View {
    let session: VaultSession
    let item: SavedViewItem
    @Environment(\.chrome) private var chrome
    @State private var hovering = false
    @State private var confirmingDelete = false

    var body: some View {
        let isOpen = session.openView?.name == item.name
        HStack(spacing: 8) {
            Image(systemName: item.isReadable ? "rectangle.stack" : "exclamationmark.triangle")
                .font(.system(size: 12, weight: .regular))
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
            Button("Delete View", role: .destructive) { confirmingDelete = true }
        }
        .confirmationDialog("Delete the view “\(item.name)”?", isPresented: $confirmingDelete) {
            Button("Delete View", role: .destructive) { try? session.deleteSavedView(item.name) }
        } message: {
            Text("The file of the view is removed from the vault and from the devices it is synchronized with.")
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default) { if item.isReadable { session.openSavedView(item.name) } }
    }
}
