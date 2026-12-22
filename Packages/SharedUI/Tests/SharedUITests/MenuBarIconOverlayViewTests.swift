#if os(macOS)
import AppKit
import Testing

@testable import SharedUI

/// The menu bar icon follows a change of the bar between dark and light at once, like the system icons (#1069). The
/// overlay of the badge delays that, so the button holds it only while a badge is shown.
@MainActor
@Suite struct MenuBarIconOverlayViewTests {
    private static let size = NSSize(width: 18, height: 18)

    private func button() -> NSButton {
        let button = NSButton(frame: NSRect(x: 0, y: 0, width: 24, height: 22))
        let icon = NSImage(size: Self.size)
        icon.isTemplate = true
        button.image = icon
        return button
    }

    private func badge() -> NSImage { NSImage(size: Self.size) }

    private func overlays(_ button: NSButton) -> [MenuBarIconOverlayView] {
        button.subviews.compactMap { $0 as? MenuBarIconOverlayView }
    }

    @Test func withoutABadgeTheButtonHoldsNoOverlay() {
        let button = button()
        #expect(MenuBarIconOverlayView.show(nil, size: Self.size, in: button) == nil)
        #expect(overlays(button).isEmpty)
    }

    @Test func aBadgeThatIsHiddenAgainLeavesNoOverlay() {
        let button = button()
        let shown = MenuBarIconOverlayView.show(badge(), size: Self.size, in: button)
        #expect(shown != nil)
        #expect(overlays(button).count == 1)
        #expect(MenuBarIconOverlayView.show(nil, size: Self.size, in: button) == nil)
        #expect(overlays(button).isEmpty)
        #expect(button.image?.isTemplate == true)
    }

    @Test func aChangedBadgeReusesTheOneOverlayCentered() {
        let button = button()
        let first = MenuBarIconOverlayView.show(badge(), size: Self.size, in: button)
        let image = badge()
        let second = MenuBarIconOverlayView.show(image, size: Self.size, in: button)
        #expect(first === second)
        #expect(overlays(button).count == 1)
        #expect(second?.image === image)
        #expect(second?.frame == NSRect(x: 3, y: 2, width: 18, height: 18))
    }

    @Test func theOverlayTakesNoClicks() {
        let overlay = MenuBarIconOverlayView(frame: NSRect(origin: .zero, size: Self.size))
        #expect(overlay.hitTest(NSPoint(x: 9, y: 9)) == nil)
    }
}
#endif
