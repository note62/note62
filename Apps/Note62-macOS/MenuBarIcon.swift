import AppKit

/// The mark of the app in the menu bar (ADR 0011, the one icon that is not from Lucide): a rounded square with a round
/// hole in it, the shape of the icon of the app. A template image, so the system draws it white or black as the bar
/// and the highlight need. Drawn as vectors, so it is sharp at every scale.
enum MenuBarIcon {
    /// The size the menu bar draws it at, in points.
    static let size = NSSize(width: 18, height: 18)

    /// The path of the mark inside `rect`: the square with the hole cut out (even-odd).
    static func path(in rect: NSRect) -> NSBezierPath {
        let side = min(rect.width, rect.height)
        let square = NSRect(
            x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side
        ).insetBy(dx: 1.5, dy: 1.5)
        let path = NSBezierPath(roundedRect: square, xRadius: square.width * 0.3, yRadius: square.width * 0.3)
        let hole = square.width * 0.46
        path.append(
            NSBezierPath(
                ovalIn: NSRect(x: square.midX - hole / 2, y: square.midY - hole / 2, width: hole, height: hole)))
        path.windingRule = .evenOdd
        return path
    }

    static let image: NSImage = {
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            path(in: rect).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Note62"
        return image
    }()
}
