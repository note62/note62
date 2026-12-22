#if canImport(AppKit) || canImport(UIKit)
import SwiftUI

/// The colors of a badge in the list of colors: those of the chip of the preview (`.badge-<color>`).
enum BadgeChip {
    static func background(_ color: BadgeColor) -> Color {
        switch color {
        case .gray: Color(red: 0x8E / 255, green: 0x8E / 255, blue: 0x93 / 255).opacity(0.2)
        case .blue: Color(red: 0x0A / 255, green: 0x84 / 255, blue: 0xFF / 255).opacity(0.15)
        case .green: Color(red: 0x30 / 255, green: 0xD1 / 255, blue: 0x58 / 255).opacity(0.15)
        case .yellow: Color(red: 0xFF / 255, green: 0xD6 / 255, blue: 0x0A / 255).opacity(0.25)
        case .orange: Color(red: 0xFF / 255, green: 0x9F / 255, blue: 0x0A / 255).opacity(0.2)
        case .red: Color(red: 0xFF / 255, green: 0x45 / 255, blue: 0x3A / 255).opacity(0.15)
        case .purple: Color(red: 0xBF / 255, green: 0x5A / 255, blue: 0xF2 / 255).opacity(0.15)
        }
    }

    static func foreground(_ color: BadgeColor) -> Color {
        switch color {
        case .gray: Color.secondary
        case .blue: Color(red: 0x0A / 255, green: 0x64 / 255, blue: 0xD6 / 255)
        case .green: Color(red: 0x1B / 255, green: 0x8A / 255, blue: 0x38 / 255)
        case .yellow: Color(red: 0x8A / 255, green: 0x6D / 255, blue: 0x00 / 255)
        case .orange: Color(red: 0xB2 / 255, green: 0x5E / 255, blue: 0x00 / 255)
        case .red: Color(red: 0xC4 / 255, green: 0x25 / 255, blue: 0x1D / 255)
        case .purple: Color(red: 0x8A / 255, green: 0x38 / 255, blue: 0xB3 / 255)
        }
    }
}
#endif
