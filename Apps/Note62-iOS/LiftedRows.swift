import IconKit
import SharedUI
import SwiftUI

// The long press and the drag of the rows of the rail and the column. Over a gradient the system must not lift the
// row itself (its colors read only on the gradient): a row of the page is lifted instead. Elsewhere the system's own.

private struct RowContextMenu<MenuItems: View>: ViewModifier {
    let title: String
    let icon: AppIcon
    @ViewBuilder let items: () -> MenuItems
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        if palette.paintsGradient {
            content.contextMenu(menuItems: items) { LiftedItem(title: title, icon: icon, palette: palette) }
        } else {
            content.contextMenu(menuItems: items)
        }
    }
}

private struct RowDrag: ViewModifier {
    let item: DraggedItem
    let title: String
    let icon: AppIcon
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        // The tree marks where the item will land, for which it has to know what is dragged.
        if palette.paintsGradient {
            content.draggable(RunningTreeDrag.shared.start(item)) {
                LiftedItem(title: title, icon: icon, palette: palette)
            }
        } else {
            content.draggable(RunningTreeDrag.shared.start(item))
        }
    }
}

extension View {
    func rowContextMenu(title: String, icon: AppIcon, @ViewBuilder items: @escaping () -> some View) -> some View {
        modifier(RowContextMenu(title: title, icon: icon, items: items))
    }

    func rowDraggable(_ item: DraggedItem, title: String, icon: AppIcon) -> some View {
        modifier(RowDrag(item: item, title: title, icon: icon))
    }
}
