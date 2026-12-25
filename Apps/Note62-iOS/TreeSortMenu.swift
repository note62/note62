import SharedUI
import SwiftUI

/// The sort order of the notes, in the bar of Notes on the iPhone (the same setting key as the sidebar of the Mac).
/// `VaultView` gives the choice to the session.
struct TreeSortMenu: View {
    static let key = "sidebarSort"

    @AppStorage(key) private var sortRaw = TreeSortOrder.nameAscending.rawValue

    var body: some View {
        Menu {
            Picker("Sort", selection: $sortRaw) {
                Text("Name (A to Z)").tag(TreeSortOrder.nameAscending.rawValue)
                Text("Name (Z to A)").tag(TreeSortOrder.nameDescending.rawValue)
            }
        } label: {
            Label("Sort", icon: .sort)
        }
    }
}
