import AppKit
import SharedUI

/// The mark of the app in the menu bar (ADR 0011, the one icon that is not from Lucide): by default a rounded square
/// with a round hole in it, the shape of the icon of the app; the user can choose another motif (heart, the digits
/// 62 of the wordmark) and the motif alone instead of the square (`MenuBarIconStyle`, #927). A template image, so
/// the system draws it white or black as the bar and the highlight need. Drawn as vectors (`IconMotifPath`), so it is
/// sharp at every scale.
@MainActor
enum MenuBarIcon {
    /// The size the menu bar draws it at, in points.
    static let size = NSSize(width: 18, height: 18)

    private static var cache: [MenuBarIconStyle: NSImage] = [:]

    /// The image of `style`, made once per style.
    static func image(_ style: MenuBarIconStyle) -> NSImage {
        if let image = cache[style] { return image }
        let side = size.width
        // Flipped, because the paths of `IconMotifPath` have y pointing down.
        let image = NSImage(size: size, flipped: true) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.translateBy(x: rect.midX - side / 2, y: rect.midY - side / 2)
            context.addPath(IconMotifPath.menuBarPath(style, side: side))
            context.setFillColor(NSColor.black.cgColor)
            context.fillPath(using: .evenOdd)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Note62"
        cache[style] = image
        return image
    }

    /// The badge of the tasks over the icon (#930): an image of the size of the icon, transparent but for the badge
    /// in the top right corner. Not a template, so it keeps its colors on any bar.
    static func badgeImage(_ badge: MenuBarTaskBadge) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            badge.draw(in: context, canvas: rect.size)
            return true
        }
        image.isTemplate = false
        return image
    }
}
