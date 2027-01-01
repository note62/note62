#if os(macOS)
import AppKit
import SwiftUI
import Testing
import ThemeKit

@testable import SharedUI

/// The colored column of the Settings window reaches its top edge (docs/09, #1706). The window is made and styled as
/// the app does and never shown.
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

        var body: some View {
            HStack(spacing: 0) {
                if extended { list.settingsColumn(palette.chrome) } else { list.background(palette.chrome) }
                palette.background.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(palette.background)
        }

        private var list: some View {
            ScrollView {
                // Something to see at the left edge, should it be drawn over the title bar when it is scrolled.
                Color.red.frame(width: 40, height: 1200).frame(maxWidth: .infinity, alignment: .leading)
            }
            .settingsScrollTop()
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
        _ palette: ThemePalette, dark: Bool = false, width: CGFloat = 225, extended: Bool = true
    ) throws -> (window: NSWindow, frame: NSView) {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        SettingsWindowStyle.apply(
            to: window, title: "Settings", background: NSColor(palette.background), minSize: Self.size)
        let host = NSHostingView(rootView: Content(palette: palette, width: width, extended: extended))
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
        let before = try window(palette, extended: false)
        let after = try window(palette)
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

    @Test func theScrolledListStaysUnderTheBar() throws {
        let (window, frame) = try window(Self.palette(.note62, dark: false))
        func scrollView(in view: NSView) -> NSScrollView? {
            view as? NSScrollView ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
        }
        let scroll = try #require(window.contentView.flatMap { scrollView(in: $0) })
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 200))
        scroll.reflectScrolledClipView(scroll.contentView)
        settle(frame)
        let image = try picture(frame)
        let bar = barHeight(window)
        // Below the bar the list, in the bar only the color.
        #expect(color(image, 20, bar + 2) != color(image, 220, bar + 2))
        #expect(color(image, 20, bar - 2) == color(image, 220, bar - 2))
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
