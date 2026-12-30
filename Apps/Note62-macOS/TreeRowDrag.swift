import IconKit
import SharedUI
import SwiftUI

/// The drag of a row of the tree. Over a gradient the system would lift the row with colors that read only there, so a
/// row of the page is lifted instead.
struct TreeRowDrag: ViewModifier {
    let vault: UUID
    let path: String
    let title: String
    let icon: AppIcon
    @Environment(\.chrome) private var chrome

    func body(content: Content) -> some View {
        let item = DraggedItem(vault: vault, path: path)
        // The tree marks where the item will land, for which it has to know what is dragged.
        if chrome.paintsGradient {
            content.draggable(RunningTreeDrag.shared.start(item)) {
                LiftedItem(title: title, icon: icon, palette: chrome)
            }
        } else {
            content.draggable(RunningTreeDrag.shared.start(item))
        }
    }
}
