#if os(macOS)
import AppKit
import Testing

@testable import SharedUI

/// The menu bar icon follows a change of the bar between dark and light at once, like the system icons (#1069): the
/// overlay in the button of the status item redraws the button and itself when the effective appearance changes.
@MainActor
@Suite struct MenuBarIconOverlayViewTests {
    private func button(badgeHidden: Bool) -> (NSButton, MenuBarIconOverlayView) {
        let icon = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            NSColor.black.setFill()
            rect.fill()
            return true
        }
        icon.isTemplate = true
        let button = NSButton()
        button.image = icon
        let overlay = MenuBarIconOverlayView()
        overlay.isHidden = badgeHidden
        button.addSubview(overlay)
        return (button, overlay)
    }

    @Test(arguments: [false, true])
    func anAppearanceChangeRedrawsTheIcon(badgeHidden: Bool) {
        let (button, overlay) = button(badgeHidden: badgeHidden)
        let icon = button.image
        for name in [NSAppearance.Name.darkAqua, .aqua, .darkAqua] {
            button.needsDisplay = false
            overlay.needsDisplay = false
            button.appearance = NSAppearance(named: name)
            #expect(button.needsDisplay, "the icon is redrawn when the bar turns \(name.rawValue)")
            #expect(overlay.needsDisplay)
            // The same template image: the system tints it for the bar, the badge keeps its colors.
            #expect(button.image === icon)
            #expect(button.image?.isTemplate == true)
        }
    }

    @Test func theOverlayTakesNoClicks() {
        let (_, overlay) = button(badgeHidden: false)
        overlay.frame = NSRect(x: 0, y: 0, width: 18, height: 18)
        #expect(overlay.hitTest(NSPoint(x: 9, y: 9)) == nil)
    }
}
#endif
