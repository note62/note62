#if canImport(AppKit)
import AppKit

extension EditorTextView {
    /// The context menu: the items for the table at the caret (none outside a table), then the submenu of the app.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        if isEditable, let tableItems = tableMenuProvider?(), !tableItems.isEmpty {
            menu?.addItem(.separator())
            for item in tableItems {
                let entry = ClosureMenuItem(title: item.title, handler: item.action)
                entry.isEnabled = item.isEnabled
                menu?.addItem(entry)
            }
        }
        guard isEditable, let extra = contextMenuProvider?(), !extra.items.isEmpty
        else { return menu }
        let submenu = NSMenu(title: extra.title)
        submenu.autoenablesItems = false
        for item in extra.items {
            let entry = ClosureMenuItem(title: item.title, handler: item.action)
            entry.isEnabled = item.isEnabled
            submenu.addItem(entry)
        }
        let parent = NSMenuItem(title: extra.title, action: nil, keyEquivalent: "")
        parent.submenu = submenu
        menu?.addItem(.separator())
        menu?.addItem(parent)
        return menu
    }
}
#endif
