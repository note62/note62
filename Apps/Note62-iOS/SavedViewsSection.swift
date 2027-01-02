import SharedUI
import SwiftUI
import ViewsKit

/// The saved views (docs/18), only when there is one: the "Views" section of the column of the iPad, and the rows of
/// Views in Notes of the iPhone.
struct SavedViewsSection: View {
    let session: VaultSession
    /// The view is shown in the note column (in a narrow window the columns are a stack).
    let showView: () -> Void
    /// The list is the screen itself (the phone layout): its title says Views, and the rows are as dense as the tree.
    var onPage = false
    @State private var unreadable = false
    @Environment(\.themePalette) private var palette

    var body: some View {
        if !session.savedViews.isEmpty {
            Section {
                ForEach(session.savedViews) { item in
                    SelectableRow(
                        selected: session.openView?.name == item.name, select: { open(item) },
                        title: Text(verbatim: item.name), icon: icon(of: item), isTree: onPage,
                        hasArrowColumn: !onPage)
                }
            } header: {
                if !onPage { SectionTitle("Views") }
            }
            .alert("This view cannot be read by this version of Note62.", isPresented: $unreadable) {
                Button("OK", role: .cancel) {}
            }
        }
    }

    private func icon(of item: SavedViewItem) -> AppIcon {
        switch item.layout {
        case .table?: .table
        case .kanban?: .kanban
        case .calendar?: .calendar
        case nil: .alert
        }
    }

    private func open(_ item: SavedViewItem) {
        guard item.isReadable else {
            unreadable = true
            return
        }
        session.openSavedView(item.name)
        showView()
    }
}
