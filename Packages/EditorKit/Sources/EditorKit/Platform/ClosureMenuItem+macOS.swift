#if canImport(AppKit)
import AppKit

/// A menu item that runs a closure.
@MainActor
final class ClosureMenuItem: NSMenuItem, NSMenuItemValidation {
    private let handler: @MainActor () -> Void
    /// Whether the item can be chosen. A menu that enables its items by itself (the context menu of the text) asks
    /// the item, so `isEnabled` alone would be overridden there.
    var isAvailable = true {
        didSet { isEnabled = isAvailable }
    }

    init(title: String, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { isAvailable }

    @objc private func fire() {
        handler()
    }
}
#endif
