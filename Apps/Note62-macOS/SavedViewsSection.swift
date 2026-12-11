import SharedUI
import SwiftUI

/// The saved views (docs/18) in the left panel under the views of tasks, with a menu for a new one. Looks like the
/// rows of the tree: the open view is a soft accent tile.
struct SavedViewsSection: View {
    let session: VaultSession
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Saved Views")
                    .chromeFont(11, .semibold)
                    .tracking(0.66)
                    .textCase(.uppercase)
                    .foregroundStyle(chrome.muted)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Menu {
                    ForEach(NewViewKind.allCases, id: \.self) { kind in
                        Button {
                            session.openNewView(kind)
                        } label: {
                            Label(ViewText.title(of: kind), systemImage: ViewText.symbol(of: kind))
                        }
                    }
                } label: {
                    Image(systemName: "plus").chromeFont(12, .medium).foregroundStyle(chrome.muted)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("New View")
                .accessibilityLabel(Text("New View"))
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
            ForEach(session.savedViews) { item in
                SavedViewRow(session: session, item: item)
            }
        }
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
                .chromeFont(11)
                .foregroundStyle(item.isReadable ? chrome.faint : chrome.dangerText)
                .frame(width: 12)
            Text(item.name).lineLimit(1).truncationMode(.tail)
        }
        .chromeFont(13, isOpen ? .semibold : .regular)
        .foregroundStyle(isOpen ? chrome.accentText : chrome.text)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7).fill(isOpen ? chrome.accentSoft : (hovering ? chrome.hover : .clear))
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
