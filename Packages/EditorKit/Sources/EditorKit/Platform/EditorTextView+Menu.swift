#if canImport(AppKit)
import AppKit

extension EditorTextView {
    /// The context menu: the items for the table at the caret (none outside a table), the actions of the app on the
    /// note, then the submenu of the app.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        if isEditable, let tableItems = tableMenuProvider?(), !tableItems.isEmpty {
            menu?.addItem(.separator())
            for item in tableItems { menu?.addItem(Self.entry(item)) }
        }
        guard isEditable, let extra = contextMenuProvider?() else { return menu }
        if !extra.noteItems.isEmpty {
            menu?.addItem(.separator())
            for item in extra.noteItems { menu?.addItem(Self.entry(item)) }
        }
        guard !extra.items.isEmpty else { return menu }
        let submenu = NSMenu(title: extra.title)
        submenu.autoenablesItems = false
        for item in extra.items { submenu.addItem(Self.entry(item)) }
        let parent = NSMenuItem(title: extra.title, action: nil, keyEquivalent: "")
        parent.submenu = submenu
        menu?.addItem(.separator())
        menu?.addItem(parent)
        return menu
    }

    private static func entry(_ item: EditorMenuItem) -> NSMenuItem {
        let entry = ClosureMenuItem(title: item.title, handler: item.action)
        entry.isAvailable = item.isEnabled
        return entry
    }
}
#endif
