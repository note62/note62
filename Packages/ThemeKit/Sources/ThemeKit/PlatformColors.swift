import Foundation

#if canImport(SwiftUI)
import SwiftUI

extension RGBA {
    /// The SwiftUI color (sRGB).
    public var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }
}
#endif

#if canImport(AppKit)
import AppKit

extension RGBA {
    /// The AppKit color (sRGB).
    public var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
}
#endif

#if canImport(UIKit)
import UIKit

extension RGBA {
    /// The UIKit color (sRGB).
    public var uiColor: UIColor {
        UIColor(red: red, green: green, blue: blue, alpha: alpha)
    }
}
#endif
