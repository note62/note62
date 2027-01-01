#if os(macOS)
import AppKit
import SwiftUI
import Testing
import ThemeKit

@testable import SharedUI

/// The colored column of the Settings window reaches its top edge (docs/09, #1706). The window is made and styled as
/// the app does and never shown.
///
/// On macOS 26 the picture of such a window has a transparent hole where a scroll view is (#1713), so the colors are
/// read from a window whose list does not scroll, and what concerns the scrolled list is tested by its layout.
@MainActor
@Suite struct SettingsColumnTests {
    private static let size = NSSize(width: 780, height: 480)

    private static func palette(_ theme: Theme, dark: Bool) -> ThemePalette {
        ThemePalette(ActiveTheme(theme: theme, appearance: dark ? .dark : .light, accent: nil, options: [:]))
            .onDialog(cards: true)
    }

    private struct Content: View {
        let palette: ThemePalette
        let width: CGFloat
        let extended: Bool
        let scrolls: Bool

        var body: some View {
            HStack(spacing: 0) {
                if extended { list.settingsColumn(palette.chrome) } else { list.background(palette.chrome) }
                palette.background.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(palette.background)
        }

        private var list: some View {
            Group {
                if scrolls {
                    ScrollView { Color.red.frame(width: 40, height: 1200).frame(maxWidth: .infinity) }
                        .settingsScrollTop()
                } else {
                    Color.clear
                }
            }
            .frame(width: width)
            .frame(maxHeight: .infinity)
        }
    }

    private func settle(_ view: NSView) {
        for _ in 0..<3 {
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    private func window(
        _ palette: ThemePalette, dark: Bool = false, width: CGFloat = 225, extended: Bool = true,
        scrolls: Bool = false
    ) throws -> (window: NSWindow, frame: NSView) {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        SettingsWindowStyle.apply(
            to: window, title: "Settings", background: NSColor(palette.background), minSize: Self.size)
        let host = NSHostingView(
            rootView: Content(palette: palette, width: width, extended: extended, scrolls: scrolls))
        window.contentView = host
        settle(host)
        return (window, try #require(host.superview))
    }

    /// The whole window as it is drawn, with its title bar.
    private func picture(_ frame: NSView) throws -> NSBitmapImageRep {
        let image = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
        frame.cacheDisplay(in: frame.bounds, to: image)
        return image
    }

    /// The color at a point of the window, from its top left corner.
    private func color(_ image: NSBitmapImageRep, _ x: CGFloat, _ y: CGFloat) -> [Int] {
        let scale = CGFloat(image.pixelsWide) / image.size.width
        let color = image.colorAt(x: Int(x * scale), y: Int(y * scale))
        return [color?.redComponent, color?.greenComponent, color?.blueComponent].map {
            Int((($0 ?? -1) * 255).rounded())
        }
    }

    private func barHeight(_ window: NSWindow) -> CGFloat { window.frame.height - window.contentLayoutRect.height }

    @Test(arguments: Theme.builtIn.map(\.id), [false, true])
    func oneColorUpToTheTopEdge(id: String, dark: Bool) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        let (window, frame) = try window(Self.palette(theme, dark: dark), dark: dark)
        let image = try picture(frame)
        // At the right end of the column, next to the title; the corners of the window are at its other end.
        let column = Set(stride(from: CGFloat(1), to: 120, by: 1).map { color(image, 220, $0) })
        #expect(column.count == 1)
        // The rest of the bar keeps the background of the page.
        let page = Set(stride(from: CGFloat(1), to: 120, by: 1).map { color(image, 230, $0) })
        #expect(page.count == 1)
        #expect(column != page)
        #expect(barHeight(window) < SettingsWindowLayout.columnOverhang)
    }

    @Test func itIsAsWideAsTheList() throws {
        let (_, frame) = try window(Self.palette(.note62, dark: false), width: 290)
        let image = try picture(frame)
        #expect(color(image, 288, 4) == color(image, 288, 100))
        #expect(color(image, 288, 4) != color(image, 292, 4))
        #expect(color(image, 292, 4) == color(image, 292, 100))
    }

    @Test func nothingInTheWindowMoves() throws {
        let palette = Self.palette(.note62, dark: false)
        let before = try window(palette, extended: false, scrolls: true)
        let after = try window(palette, scrolls: true)
        func places(_ window: NSWindow) -> [NSRect] {
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            return [window.frame, window.contentLayoutRect, window.contentView?.frame ?? .zero]
                + buttons.compactMap { window.standardWindowButton($0) }.map { $0.convert($0.bounds, to: nil) }
        }
        #expect(places(before.window) == places(after.window))
        #expect(places(after.window).count == 6)
        #expect(!after.window.styleMask.contains(.fullSizeContentView))
    }

    /// The bar over the column is still the bar: a click there does not reach the content.
    @Test func theTitleBarIsClickedAsBefore() throws {
        let (window, frame) = try window(Self.palette(.note62, dark: false))
        let content = try #require(window.contentView)
        let bar = barHeight(window)
        for x in [150, 200, 220] as [CGFloat] {
            let hit = frame.hitTest(NSPoint(x: x, y: frame.bounds.height - bar / 2))
            #expect(hit?.isDescendant(of: content) != true)
        }
    }

    private func scrollView(of window: NSWindow) throws -> NSScrollView {
        func find(in view: NSView) -> NSScrollView? {
            view as? NSScrollView ?? view.subviews.lazy.compactMap { find(in: $0) }.first
        }
        return try #require(window.contentView.flatMap { find(in: $0) })
    }

    @Test func theScrolledListStaysUnderTheBar() throws {
        let (window, frame) = try window(Self.palette(.note62, dark: false), scrolls: true)
        let scroll = try scrollView(of: window)
        let list = try #require(scroll.documentView)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 200))
        scroll.reflectScrolledClipView(scroll.contentView)
        settle(frame)
        let bar = window.contentLayoutRect.maxY
        // The scrolled list would reach over the bar; what is seen of it ends at the bar.
        #expect(list.convert(list.bounds, to: nil).maxY > bar + 100)
        #expect(list.convert(list.visibleRect, to: nil).maxY == bar)
    }

    /// The list paints no background of its own, so the color of the column is seen behind it. Its place in the
    /// picture has this color, or nothing at all (macOS 26).
    @Test func theColorIsSeenBehindTheList() throws {
        let (window, frame) = try window(Self.palette(.note62, dark: false), scrolls: true)
        let scroll = try scrollView(of: window)
        #expect(!scroll.drawsBackground)
        #expect(!scroll.contentView.drawsBackground)
        let image = try picture(frame)
        let scale = CGFloat(image.pixelsWide) / image.size.width
        let alpha = image.colorAt(x: Int(220 * scale), y: Int(100 * scale))?.alphaComponent
        #expect(alpha == 0 || color(image, 220, 100) == color(image, 220, 4))
    }

    /// The system draws the title in the color of labels; it lies on the column.
    @Test(arguments: Theme.builtIn.map(\.id), [false, true])
    func theTitleReadsOnTheColumn(id: String, dark: Bool) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        let column = NSColor(Self.palette(theme, dark: dark).chrome)
        var ratio = 0.0
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            guard let title = Self.rgba(.labelColor), let ground = Self.rgba(column) else { return }
            ratio = Contrast.ratio(title.composited(over: ground), ground)
        }
        #expect(ratio >= Contrast.aaNormalText)
    }

    private static func rgba(_ color: NSColor) -> RGBA? {
        guard let color = color.usingColorSpace(.sRGB) else { return nil }
        return RGBA(
            red: color.redComponent, green: color.greenComponent, blue: color.blueComponent,
            alpha: color.alphaComponent)
    }

    @Test func theAppUsesIt() throws {
        let url = ControlRulesSourceTests.repositoryRoot.appendingPathComponent("Apps/Note62-macOS/SettingsView.swift")
        let view = try String(contentsOf: url, encoding: .utf8)
        #expect(view.contains(".settingsColumn(chrome.chrome)"))
        #expect(!view.contains(".background(chrome.chrome)"))
    }
}
#endif
