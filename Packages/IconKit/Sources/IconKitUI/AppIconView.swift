import IconKit
import SwiftUI

extension AppIcon {
    /// The icon as a template image of its natural size (24 pt): it takes the color of `foregroundStyle`. Use
    /// `AppIconView` where the icon has to be a given size.
    @MainActor public var image: Image {
        let lines = CurrentIconLines.shared.lines
        guard lines == .standard else { return image(size: IconLines.grid, lines: lines).renderingMode(.template) }
        return bundledImage
    }

    /// The image of the file, with the lines Lucide draws.
    var bundledImage: Image {
        #if canImport(AppKit)
        Image(nsImage: nsImage).renderingMode(.template)
        #else
        Image(uiImage: uiImage).renderingMode(.template)
        #endif
    }

    /// The icon as an image of the size of a `Label` (15 pt on the Mac, 18 pt on iOS). It is a plain `Image`, so
    /// that menus show it, too (a menu ignores a custom view in the icon of a label).
    @MainActor public var labelImage: Image {
        image(size: Self.labelSize, lines: CurrentIconLines.shared.lines)
    }

    func image(size: CGFloat, lines: IconLines) -> Image {
        #if canImport(AppKit)
        Image(nsImage: nsImage(size: size, lines: lines))
        #else
        Image(uiImage: uiImage(size: size, lines: lines))
        #endif
    }

    /// The side of the icon of a `Label`.
    public static var labelSize: CGFloat {
        #if os(macOS)
        15
        #else
        18
        #endif
    }

    /// The size of an icon next to body text.
    public static var bodySize: CGFloat {
        #if os(macOS)
        14
        #else
        18
        #endif
    }
}

/// An icon of the app at a size in points (the icon is square). It is a template: the color comes from
/// `foregroundStyle`. On iOS the size follows the text size of the person.
public struct AppIconView: View {
    private let icon: AppIcon
    @Environment(\.iconLines) private var ownLines
    @ScaledMetric private var size: CGFloat

    public init(_ icon: AppIcon, size: CGFloat = AppIcon.bodySize) {
        self.icon = icon
        _size = ScaledMetric(wrappedValue: size, relativeTo: .body)
    }

    public var body: some View {
        let lines = ownLines ?? CurrentIconLines.shared.lines
        if lines == .standard {
            icon.bundledImage.resizable().scaledToFit().frame(width: size, height: size)
        } else {
            // A click between the lines belongs to the icon, as with an image.
            IconShape(icon: icon, lines: lines).frame(width: size, height: size).contentShape(Rectangle())
        }
    }
}

extension Label where Title == Text, Icon == Image {
    @MainActor public init(_ titleKey: LocalizedStringKey, icon: AppIcon) {
        self.init {
            Text(titleKey)
        } icon: {
            icon.labelImage
        }
    }

    @_disfavoredOverload
    @MainActor public init<S: StringProtocol>(_ title: S, icon: AppIcon) {
        self.init {
            Text(title)
        } icon: {
            icon.labelImage
        }
    }
}

extension Button where Label == SwiftUI.Label<Text, Image> {
    @MainActor public init(_ titleKey: LocalizedStringKey, icon: AppIcon, action: @escaping @MainActor () -> Void) {
        self.init(action: action) { SwiftUI.Label(titleKey, icon: icon) }
    }
}

extension Menu where Label == SwiftUI.Label<Text, Image> {
    @MainActor public init(_ titleKey: LocalizedStringKey, icon: AppIcon, @ViewBuilder content: () -> Content) {
        self.init(content: content) { SwiftUI.Label(titleKey, icon: icon) }
    }
}

extension ContentUnavailableView
where Label == SwiftUI.Label<Text, AppIconView>, Description == Text, Actions == EmptyView {
    @MainActor public init(_ titleKey: LocalizedStringKey, icon: AppIcon, description: Text) {
        self.init {
            SwiftUI.Label {
                Text(titleKey)
            } icon: {
                AppIconView(icon, size: 44)
            }
        } description: {
            description
        }
    }
}

extension ContentUnavailableView
where Label == SwiftUI.Label<Text, AppIconView>, Description == EmptyView, Actions == EmptyView {
    @MainActor public init(_ titleKey: LocalizedStringKey, icon: AppIcon) {
        self.init {
            SwiftUI.Label {
                Text(titleKey)
            } icon: {
                AppIconView(icon, size: 44)
            }
        } description: {
            EmptyView()
        }
    }
}

/// A tab of a `TabView` (iOS): the tab bar sizes the template image itself.
extension Tab where Value: Hashable, Label == SwiftUI.Label<Text, Image>, Content: View {
    @MainActor public init(
        _ titleKey: LocalizedStringKey, icon: AppIcon, value: Value, @ViewBuilder content: () -> Content
    ) {
        self.init(value: value, content: content) {
            SwiftUI.Label {
                Text(titleKey)
            } icon: {
                icon.image
            }
        }
    }
}

extension AppIcon {
    /// The bundled SVG of the icon (the `Icons` folder of the resources of `IconKitUI`).
    var svgURL: URL? {
        Bundle.module.url(forResource: assetName, withExtension: "svg", subdirectory: "Icons")
    }

    /// The SVG of the icon as a standalone image of `side` points drawn in `color` (a CSS color), for a place that
    /// shows a picture and has no view (the placeholder of an attachment in the preview). `nil` when it is missing.
    public func svgData(side: Int, color: String) -> Data? {
        guard let url = svgURL, var text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        text = text.replacingOccurrences(of: "stroke=\"#000000\"", with: "stroke=\"\(color)\"")
        text = text.replacingOccurrences(of: "width=\"24\"", with: "width=\"\(side)\"")
        text = text.replacingOccurrences(of: "height=\"24\"", with: "height=\"\(side)\"")
        return Data(text.utf8)
    }
}

#if canImport(AppKit)
import AppKit

extension AppIcon {
    /// The icon as a template `NSImage` for AppKit. The SVG is read from the bundle as a plain file: an SVG inside a
    /// compiled asset catalog did not render on macOS 15 (the image was empty), reading the file works there.
    public var nsImage: NSImage {
        let image = svgURL.flatMap { NSImage(contentsOf: $0) } ?? NSImage()
        image.isTemplate = true
        return image
    }

    /// A template copy of the icon of a given side in points.
    public func nsImage(size: CGFloat) -> NSImage {
        let image = (nsImage.copy() as? NSImage) ?? nsImage
        image.size = NSSize(width: size, height: size)
        image.isTemplate = true
        return image
    }

    /// The same with other lines. The image is drawn when it is shown, so it is sharp on every screen.
    public func nsImage(size: CGFloat, lines: IconLines) -> NSImage {
        guard lines != .standard else { return nsImage(size: size) }
        let path = IconOutline.path(of: self, lines: lines, side: size, flipped: true).cgPath
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.addPath(path)
            context.fillPath()
            return true
        }
        image.isTemplate = true
        return image
    }
}
#endif

#if canImport(UIKit)
import UIKit

extension AppIcon {
    /// The icon as a template `UIImage` for UIKit (the keyboard bar). UIKit cannot read a standalone SVG, so it comes
    /// from the compiled asset catalog (`Resources/Icons.xcassets`, the same files as `Icons`).
    public var uiImage: UIImage {
        (UIImage(named: assetName, in: .module, with: nil) ?? UIImage()).withRenderingMode(.alwaysTemplate)
    }

    /// A template image of the icon of a given side in points, drawn at the scale of the screen.
    public func uiImage(size: CGFloat, lines: IconLines = .standard) -> UIImage {
        let side = CGSize(width: size, height: size)
        let renderer = UIGraphicsImageRenderer(size: side)
        let drawn = renderer.image { context in
            if lines == .standard {
                uiImage.draw(in: CGRect(origin: .zero, size: side))
            } else {
                context.cgContext.addPath(IconOutline.path(of: self, lines: lines, side: size).cgPath)
                context.cgContext.fillPath()
            }
        }
        return drawn.withRenderingMode(.alwaysTemplate)
    }
}
#endif
