import AppKit

/// The window of the desk under the icon: a panel that does not activate the app when it takes the keyboard.
final class DeskPanel: NSPanel {
    private static let size = NSSize(width: 500, height: 400)

    init(contentViewController: NSViewController) {
        super.init(
            contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        self.contentViewController = contentViewController
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        contentView?.wantsLayer = true
        contentView?.layer?.cornerRadius = 10
        contentView?.layer?.masksToBounds = true
        setContentSize(Self.size)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Makes the panel `height` high (at most the screen), its top edge staying under the icon.
    func fit(height: CGFloat) {
        let limit = (screen?.visibleFrame.height).map { $0 - 8 } ?? height
        let wanted = min(height, limit)
        guard wanted > 0, abs(wanted - frame.height) > 0.5 else { return }
        let top = frame.maxY
        setFrame(NSRect(x: frame.minX, y: top - wanted, width: frame.width, height: wanted), display: true)
    }

    /// Puts the panel under the icon, inside the visible part of its screen.
    func place(under button: NSStatusBarButton, size: CGSize) {
        setContentSize(size)
        guard let window = button.window else { return }
        let icon = window.convertToScreen(button.convert(button.bounds, to: nil))
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? icon
        let x = min(max(icon.midX - size.width / 2, visible.minX + 8), visible.maxX - size.width - 8)
        setFrameOrigin(NSPoint(x: x, y: icon.minY - size.height - 4))
    }
}
