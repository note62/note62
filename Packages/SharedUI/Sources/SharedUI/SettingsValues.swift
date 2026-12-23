import Foundation
import SwiftUI
import ThemeKit

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// "Search the text of attachments" (Settings › Attachments, #907): one key for the Mac, the iPhone and the iPad.
public enum AttachmentSearchPreference {
    public static let key = "searchesAttachments"

    /// The only place of the default: on on the Mac, off on the iPhone and iPad, where reading every image and PDF
    /// costs battery the user did not ask for (#1158).
    public static var isOnByDefault: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    public static func isOn(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? isOnByDefault
    }
}

/// The text of the field of a list of folders (the dimmed folders, a folder option of a theme).
public enum FolderListText {
    /// Folders separated by commas, without the spaces and slashes around them.
    public static func folders(in text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " /")) }
            .filter { !$0.isEmpty }
    }
}

extension OptionValue {
    public var boolValue: Bool? { if case .bool(let value) = self { value } else { nil } }
    public var numberValue: Double? { if case .number(let value) = self { value } else { nil } }
    public var stringValue: String? { if case .string(let value) = self { value } else { nil } }
    public var foldersValue: [String]? { if case .strings(let value) = self { value } else { nil } }
}

extension Color {
    /// The color in sRGB, `nil` when it has no components in that space.
    public var rgba: RGBA? {
        #if canImport(AppKit)
        guard let color = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        return RGBA(
            red: Double(color.redComponent), green: Double(color.greenComponent), blue: Double(color.blueComponent),
            alpha: 1)
        #else
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        guard UIColor(self).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        // A color of a wider gamut has components outside 0...1; the stored hex is sRGB.
        let clamped = { (value: CGFloat) in Double(min(max(value, 0), 1)) }
        return RGBA(red: clamped(red), green: clamped(green), blue: clamped(blue), alpha: 1)
        #endif
    }
}

extension AccentPreset {
    public var title: LocalizedStringKey {
        switch self {
        case .blue: "Blue"
        case .purple: "Purple"
        case .pink: "Pink"
        case .red: "Red"
        case .orange: "Orange"
        case .green: "Green"
        case .graphite: "Graphite"
        }
    }
}

extension AppearanceMode {
    public var title: LocalizedStringKey {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

extension NoteSurface {
    public var title: LocalizedStringKey {
        switch self {
        case .followApp: "Same as App"
        case .light: "Light Background"
        case .dark: "Dark Background"
        }
    }
}
