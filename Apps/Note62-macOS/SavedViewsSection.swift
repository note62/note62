import SharedUI
import SwiftUI

/// The saved views (docs/18) in the left panel, above the tree, with a menu for a new one.
struct SavedViewsSection: View {
    let session: VaultSession

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Views")
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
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
                    Image(systemName: "plus")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("New View")
                .accessibilityLabel(Text("New View"))
            }
            .padding(.horizontal, 12)
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(session.savedViews) { item in
                        row(item)
                    }
                }
                .padding(.horizontal, 8)
            }
            .frame(maxHeight: 132)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 6)
    }

    private func row(_ item: SavedViewItem) -> some View {
        let isOpen = session.openView?.name == item.name
        return Button {
            session.openSavedView(item.name)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: item.isReadable ? "rectangle.stack" : "exclamationmark.triangle")
                    .foregroundStyle(item.isReadable ? Color.accentColor : .orange)
                Text(item.name).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: 26)
            .background(isOpen ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!item.isReadable)
        .help(item.isReadable ? Text(item.name) : Text("This view cannot be read by this version of Note62."))
        .contextMenu {
            Button("Delete View", role: .destructive) { try? session.deleteSavedView(item.name) }
        }
    }
}
