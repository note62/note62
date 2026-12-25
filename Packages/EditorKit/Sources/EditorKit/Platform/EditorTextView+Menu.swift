#if canImport(AppKit)
import AppKit

extension EditorTextView {
    /// The context menu: the items for the table at the caret (none outside a table), "Make Badge" over a selection,
    /// the actions of the app on the note, then the submenu of the app.
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        if isEditable, let tableItems = tableMenuProvider?(), !tableItems.isEmpty {
            menu?.addItem(.separator())
            for item in tableItems { menu?.addItem(Self.entry(item)) }
        }
        if isEditable, let badge = (delegate as? EditorController)?.badgeMenu() {
            menu?.addItem(.separator())
            menu?.addItem(Self.submenu(badge.title, badge.items))
        }
        guard isEditable, let extra = contextMenuProvider?() else { return menu }
        if !extra.noteItems.isEmpty {
            menu?.addItem(.separator())
            for item in extra.noteItems { menu?.addItem(Self.entry(item)) }
        }
        guard !extra.items.isEmpty else { return menu }
        menu?.addItem(.separator())
        menu?.addItem(Self.submenu(extra.title, extra.items))
        return menu
    }

    private static func submenu(_ title: String, _ items: [EditorMenuItem]) -> NSMenuItem {
        let submenu = NSMenu(title: title)
        submenu.autoenablesItems = false
        for item in items { submenu.addItem(entry(item)) }
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        parent.submenu = submenu
        return parent
    }

    private static func entry(_ item: EditorMenuItem) -> NSMenuItem {
        let entry = ClosureMenuItem(title: item.title, handler: item.action)
        entry.isAvailable = item.isEnabled
        return entry
    }
}
#endif
