#if canImport(AppKit)
import AppKit
import Testing

@testable import EditorKit

/// An item of the context menu that the app disables stays disabled, also in a menu that enables its items by
/// itself (the context menu of the text, #1097): the item answers the validation of the menu.
@MainActor
@Suite struct ClosureMenuItemTests {
    @Test func aDisabledItemStaysDisabledInAMenuThatEnablesItsItems() {
        let item = ClosureMenuItem(title: "Delete Completed and Cancelled Tasks…") {}
        item.isAvailable = false
        let menu = NSMenu()
        menu.autoenablesItems = true
        menu.addItem(item)
        menu.update()
        #expect(!item.isEnabled)
        #expect(!item.validateMenuItem(item))
        item.isAvailable = true
        #expect(item.validateMenuItem(item))
        #expect(item.isEnabled)
    }
}
#endif
