import CoreGraphics
import CoreText
import Foundation
import TasksKit

/// The badge with the number of tasks on the menu bar icon (docs/07, docs/09 "Ikona v menubaru", #930): the same
/// count as the Dock badge (due today or overdue), red when at least one task is overdue, else Note62 blue. It is
/// drawn on its own, over the template image of the icon, so the icon keeps following the bar. The rules and the
/// drawing are here, free of windows, so they are tested without them; the app only puts the badge over the button.
public struct MenuBarTaskBadge: Equatable, Sendable {
    public enum Tone: Sendable, Equatable {
        /// Only tasks due today: Note62 blue (fixed, not the accent of the theme).
        case today
        /// At least one overdue task: red.
        case overdue

        /// The fill as 8-bit red, green and blue.
        public var rgb: [Int] {
            switch self {
            case .today: return [0x1F, 0x6F, 0xEB]
            case .overdue: return [0xFF, 0x3B, 0x30]
            }
        }
    }

    public let count: Int
    public let tone: Tone

    public init(count: Int, tone: Tone) {
        self.count = count
        self.tone = tone
    }

    /// The badge for the counts of the open vault, or `nil` (nothing drawn) when there is nothing due or the Dock
    /// badge is not allowed: the badge follows the same switch as the one on the Dock icon (System Settings ›
    /// Notifications, `DockBadgePolicy`) or the switch "Badge on the menu bar icon" is off (`enabled`, #952).
    public static func make(
        today: Int, overdue: Int, authorization: BadgeAuthorization, enabled: Bool = true
    ) -> MenuBarTaskBadge? {
        let count = today + overdue
        guard enabled, count > 0, authorization == .allowed else { return nil }
        return MenuBarTaskBadge(count: count, tone: overdue > 0 ? .overdue : .today)
    }

    /// The text in the badge; large counts are shortened so the badge stays small.
    public var label: String { count > 99 ? "99+" : String(count) }

    static let height: CGFloat = 10
    /// How far the badge reaches over the icon when there is room enough beside it.
    static let overlap: CGFloat = 4
    /// How far the badge stands over the top edge of the icon when there is room enough above it.
    static let rise: CGFloat = 2
    /// The room a button with a badge has at each side of the icon.
    static let sideRoom: CGFloat = 6

    /// The length of the status item while a badge is shown (#1699). A square item is 22 pt wide and leaves 2 pt beside
    /// the icon, so a badge at the edge of the icon would be cut off.
    public static func itemLength(icon: CGSize, thickness: CGFloat) -> CGFloat {
        max(thickness, icon.width + 2 * sideRoom)
    }

    /// The badge at the top right edge of the icon, which is a box of `icon` in the middle of `canvas` (the button of
    /// the status item), in coordinates with y pointing up. It starts just before the right edge of the icon and grows
    /// to the right, so the motif stays readable (#1699); only where the canvas ends it grows to the left. It never
    /// leaves the canvas, which would cut it off.
    public func rect(in canvas: CGSize, icon: CGSize) -> CGRect {
        let width = min(canvas.width, max(Self.height, CGFloat(label.count) * 4.6 + 3))
        let right = (canvas.width + icon.width) / 2
        let top = (canvas.height + icon.height) / 2
        return CGRect(
            x: min(right - Self.overlap, canvas.width - width), y: min(top + Self.rise, canvas.height) - Self.height,
            width: width, height: Self.height)
    }

    /// Draws the badge into `context` (y pointing up): a pill in the color of the tone with the count in white.
    public func draw(in context: CGContext, canvas: CGSize, icon: CGSize) {
        let rect = rect(in: canvas, icon: icon)
        let color = tone.rgb.map { CGFloat($0) / 255 }
        context.saveGState()
        context.setFillColor(CGColor(srgbRed: color[0], green: color[1], blue: color[2], alpha: 1))
        let radius = rect.height / 2
        context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.fillPath()

        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 7.5, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: attributes))
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        context.textPosition = CGPoint(x: rect.midX - bounds.midX, y: rect.midY - bounds.midY)
        CTLineDraw(line, context)
        context.restoreGState()
    }
}
