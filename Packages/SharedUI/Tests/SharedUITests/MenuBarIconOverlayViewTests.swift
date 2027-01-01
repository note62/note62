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

    private func badge(_ count: Int = 3) -> MenuBarTaskBadge { MenuBarTaskBadge(count: count, tone: .today) }

    private func overlays(_ button: NSButton) -> [MenuBarIconOverlayView] {
        button.subviews.compactMap { $0 as? MenuBarIconOverlayView }
    }

    @Test func withoutABadgeTheButtonHoldsNoOverlay() {
        let button = button()
        #expect(MenuBarIconOverlayView.show(nil, icon: Self.size, in: button) == nil)
        #expect(overlays(button).isEmpty)
    }

    @Test func aBadgeThatIsHiddenAgainLeavesNoOverlay() {
        let button = button()
        let shown = MenuBarIconOverlayView.show(badge(), icon: Self.size, in: button)
        #expect(shown != nil)
        #expect(overlays(button).count == 1)
        #expect(MenuBarIconOverlayView.show(nil, icon: Self.size, in: button) == nil)
        #expect(overlays(button).isEmpty)
        #expect(button.image?.isTemplate == true)
    }

    @Test func aChangedBadgeReusesTheOneOverlayOverTheWholeButton() {
        let button = button()
        let first = MenuBarIconOverlayView.show(badge(), icon: Self.size, in: button)
        let second = MenuBarIconOverlayView.show(badge(12), icon: Self.size, in: button)
        #expect(first === second)
        #expect(overlays(button).count == 1)
        #expect(second?.frame == button.bounds)
    }

    /// The system sizes the button after it is made; the badge is drawn in the size the button has then.
    @Test func theBadgeFollowsTheSizeOfTheButton() throws {
        let button = button()
        let overlay = try #require(MenuBarIconOverlayView.show(badge(), icon: Self.size, in: button))
        button.setFrameSize(NSSize(width: 34, height: 24))
        #expect(overlay.frame == button.bounds)
        let image = try #require(overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds))
        overlay.cacheDisplay(in: overlay.bounds, to: image)
        let scale = CGFloat(image.pixelsWide) / overlay.bounds.width
        // The badge is 10 pt wide from x = 22 (4 pt before the right edge of the icon); row 0 is the top.
        func alpha(_ x: CGFloat, _ y: CGFloat) throws -> CGFloat {
            try #require(image.colorAt(x: Int(x * scale), y: Int(y * scale))).alphaComponent
        }
        #expect(try alpha(23.5, 6) == 1)
        #expect(try alpha(30.5, 6) == 1)
        #expect(try alpha(20, 6) == 0)
        #expect(try alpha(33, 6) == 0)
    }

    @Test func theOverlayTakesNoClicks() {
        let overlay = MenuBarIconOverlayView(frame: NSRect(origin: .zero, size: Self.size))
        #expect(overlay.hitTest(NSPoint(x: 9, y: 9)) == nil)
    }
}
#endif
