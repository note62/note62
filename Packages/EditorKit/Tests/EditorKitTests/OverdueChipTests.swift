#if canImport(AppKit)
import AppKit
import Testing
import ThemeKit

@testable import EditorKit

/// An overdue date in the editor (docs/03): the red of the app over the color of a date, or the pair of a theme that
/// sets `overdue.*` (#1653).
@MainActor @Suite struct OverdueChipTests {
    private static let themes: [Theme] = [.note62, .paper, .highContrast, .studio, .ocean]

    /// Draws a line with a date that has the attributes of the highlighter; gives how many pixels have each color.
    private func drawn(_ text: String, style: EditorStyle, caret: Int) throws -> (RGBA) -> Int {
        let content = NSTextContentStorage()
        let manager = NSTextLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 400, height: 100))
        let chrome = EditorChrome(style: style)
        chrome.selection = NSRange(location: caret, length: 0)
        let factory = FragmentFactory(chrome: chrome)
        manager.delegate = factory
        manager.textContainer = container
        content.addTextLayoutManager(manager)
        content.textStorage?.setAttributedString(
            NSAttributedString(
                string: text,
                attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 40, weight: .bold),
                    .foregroundColor: style.color(.dateFG), .editorChip: ChipKind.date.rawValue,
                ]))
        manager.ensureLayout(for: manager.documentRange)
        let fragment = try #require(manager.textLayoutFragment(for: manager.documentRange.location))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil, width: 400, height: 100, bitsPerComponent: 8, bytesPerRow: 1600, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(style.backgroundColor.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 100))
        context.translateBy(x: 0, y: 100)
        context.scaleBy(x: 1, y: -1)
        fragment.draw(at: CGPoint(x: 20, y: 20), in: context)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let pixels = Array(UnsafeBufferPointer(start: data, count: 160_000))
        return { color in
            let wanted = [color.red, color.green, color.blue].map { Int(($0 * 255).rounded()) }
            return stride(from: 0, to: pixels.count, by: 4).count { start in
                (0..<3).allSatisfy { abs(Int(pixels[start + $0]) - wanted[$0]) <= 3 }
            }
        }
    }

    @Test(arguments: Appearance.allCases) func copenhagenDrawsItsOwnPair(appearance: Appearance) throws {
        let style = EditorStyle(theme: .copenhagen, appearance: appearance)
        let tokens = style.tokens
        #expect(Contrast.ratio(tokens[.overdueFG], tokens[.overdueBG]) >= Contrast.aaNormalText)
        let overdue = try drawn("@2020-01-01", style: style, caret: 0)
        #expect(overdue(tokens[.overdueBG]) > 1000)
        #expect(overdue(tokens[.overdueFG]) > 200)
        #expect(overdue(tokens[.dateFG]) == 0)
        // A later date, and a date the caret is in, have the text of a date.
        let later = try drawn("@2999-01-01", style: style, caret: 0)
        #expect(later(tokens[.dateFG]) > 200 && later(tokens[.overdueBG]) == 0)
        let open = try drawn("@2020-01-01", style: style, caret: 4)
        #expect(open(tokens[.dateFG]) > 200 && open(tokens[.overdueBG]) == 0)
    }

    @Test(arguments: Appearance.allCases) func theThemesFromBeforeKeepTheRed(appearance: Appearance) throws {
        for theme in Self.themes {
            let style = EditorStyle(theme: theme, appearance: appearance)
            #expect(style.overdueChip == nil, "\(theme.id)")
            let overdue = try drawn("@2020-01-01", style: style, caret: 0)
            #expect(overdue(style.tokens[.dateFG]) > 200, "\(theme.id)")
            #expect(overdue(style.tokens[.overdueBG]) == 0, "\(theme.id)")
        }
    }
}
#endif
