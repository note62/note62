import IconKit
import SwiftUI

/// The square check box of a habit (the one of a task is round): it checks or unchecks today. The fills are the
/// state colors of the palette, which hold their contrast against its page, so the mark on them is drawn in the
/// color of the page.
public struct HabitMarkBox: View {
    private let mark: HabitMark
    private let palette: ThemePalette
    private let side: CGFloat

    public init(_ mark: HabitMark, palette: ThemePalette, side: CGFloat) {
        self.mark = mark
        self.palette = palette
        self.side = side
    }

    public var body: some View {
        let square = RoundedRectangle(cornerRadius: side / 4, style: .continuous)
        ZStack {
            switch mark {
            case .done:
                square.fill(palette.success)
                symbol(.check).foregroundStyle(palette.background)
            case .doneToday:
                square.strokeBorder(palette.success, lineWidth: 1.5)
                symbol(.check).foregroundStyle(palette.success)
            case .open:
                square.strokeBorder(palette.faint, lineWidth: 1.5)
            case .urgent:
                square.fill(palette.warning)
                // Lucide has no bare exclamation mark.
                Text(verbatim: "!").font(.system(size: side * 0.75, weight: .heavy))
                    .foregroundStyle(palette.background)
            case .missed:
                square.fill(palette.dangerText)
                symbol(.close).foregroundStyle(palette.background)
            }
        }
        .frame(width: side, height: side)
    }

    private func symbol(_ icon: AppIcon) -> some View {
        AppIconView(icon, size: side * 0.7)
    }
}
