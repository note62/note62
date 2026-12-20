import Foundation
import Testing
import ThemeKit

@testable import SharedUI

/// #1000: the Note History popover opened from the note bar of a light note surface in a dark window had a light
/// palette (header, texts, the right pane) and a dark AppKit `List` with rows in the dark text of that palette. The
/// palette of a popover and the appearance its AppKit controls are drawn in must be one and the same.
@MainActor
@Suite struct PopoverAppearanceSourceTests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func appSource(_ file: String) throws -> String {
        try String(
            contentsOf: Self.repoRoot.appendingPathComponent("Apps/Note62-macOS/" + file), encoding: .utf8)
    }

    /// The palette a popover of the note bar gets (`solidPopover` scopes the palette of its anchor to the page) is of
    /// the other appearance than the window in the mixed appearance, in every built-in theme and both ways round: the
    /// scheme of the window cannot be the one the popover is drawn in.
    @Test func popoverOfTheNoteBarHasThePageAppearanceNotTheWindowOne() {
        for theme in Theme.builtIn {
            for (app, surface) in [(Appearance.dark, Appearance.light), (.light, .dark)] {
                let palettes = WindowPalettes(
                    app: ActiveTheme(theme: theme, appearance: app, accent: nil, options: [:]),
                    surface: ActiveTheme(theme: theme, appearance: surface, accent: nil, options: [:]))
                let popover = palettes.palette(for: .noteBar(.note)).scoped(to: .page)
                let name = "\(theme.name) \(app) window, \(surface) surface"
                #expect(popover.isDark == (surface == .dark), "\(name)")
                #expect(palettes.frame.isDark == (app == .dark), "\(name)")
                #expect(popover.colorScheme == (surface == .dark ? .dark : .light), "\(name)")
                // The texts of the rows read on the popover and on the selection of the list.
                let tokens = popover.resolved
                let panel = tokens[.chrome].withAlpha(1)
                #expect(Contrast.ratio(tokens[.text], panel) >= 4.5, "text \(name)")
                #expect(Contrast.ratio(tokens[.textMuted], panel) >= 3, "muted \(name)")
            }
        }
    }

    /// Every popover and sheet gets its palette from `solidPopover` (also inside `themedSheet`): it has to give the
    /// AppKit controls of the popover (a `List`, a checkbox, a text editor) the appearance of that very palette, the
    /// window of the popover too, not leave them in the scheme of the window it opens from.
    @Test func solidPopoverDrawsInTheAppearanceOfItsPalette() throws {
        let popover = try appSource("DuePopover.swift")
        #expect(popover.contains(".environment(\\.colorScheme, chrome.colorScheme)"))
        #expect(popover.contains(".preferredColorScheme(pinsScheme ? chrome.colorScheme : nil)"))
        // The sheet of a root window already has the scheme of the mode; its palette is read below it and given to
        // `solidPopover` from outside, so the scheme `solidPopover` sets is the one of that palette, not of the
        // palette the sheet inherits from the root of the window.
        let sheet = try appSource("ThemedSheet.swift")
        let solid = try #require(sheet.range(of: ".solidPopover(pinsScheme: false)"))
        let palette = try #require(sheet.range(of: ".environment(\\.chrome, ChromePalette(active))"))
        #expect(solid.lowerBound < palette.lowerBound)
    }

    /// The list of versions draws on the background of the popover, and the texts of a selected row are the ones made
    /// for the selection, not the dark texts of the page on the blue of the selection.
    @Test func historyListTakesThePaletteOfThePopover() throws {
        let history = try appSource("NoteHistoryView.swift")
        #expect(history.contains(".scrollContentBackground(.hidden)"))
        #expect(history.contains("@Environment(\\.backgroundProminence)"))
        #expect(history.contains("chrome.onAccentFill"))
        #expect(history.contains(".solidPopover()"))
    }
}
