import Foundation
import Testing
import ThemeKit

@testable import SharedUI

@MainActor
@Suite struct WindowPalettesTests {
    /// A dark window with a light page, the case from the issue.
    private func darkFrameLightPage(theme: Theme = .note62) -> WindowPalettes {
        WindowPalettes(
            app: ActiveTheme(theme: theme, appearance: .dark, accent: nil, options: [:]),
            surface: ActiveTheme(theme: theme, appearance: .light, accent: nil, options: [:]))
    }

    @Test func activeTabNoteBarAndTaskListUseThePage() {
        let palettes = darkFrameLightPage()
        #expect(palettes.page != palettes.frame)
        #expect(palettes.palette(for: .activeTab(.note)) == palettes.page)
        #expect(palettes.palette(for: .noteBar(.note)) == palettes.page)
        #expect(palettes.palette(for: .activeTab(.tasks)) == palettes.page)
        #expect(palettes.palette(for: .taskList) == palettes.page)
        // The page is light: its background is the background token of the light palette, not the dark frame.
        #expect(palettes.palette(for: .activeTab(.note)).background == palettes.page.background)
        #expect(palettes.page.background != palettes.frame.background)
    }

    @Test func inactiveTabsAndFrameStayInTheFrame() {
        let palettes = darkFrameLightPage()
        #expect(palettes.palette(for: .frame) == palettes.frame)
    }

    /// Table, Kanban and calendar (#897) take the palette of the note surface, as the editor and the preview do:
    /// background, text, cards and grid; the frame (bars, sidebar) keeps the one of the app.
    @Test func savedViewsUseThePageNotTheFrame() throws {
        let palettes = darkFrameLightPage()
        #expect(palettes.page != palettes.frame)
        #expect(palettes.palette(for: .viewPanel) == palettes.page)
        #expect(palettes.palette(for: .viewPanel).background != palettes.frame.background)
        #expect(palettes.palette(for: .activeTab(.view)) == palettes.palette(for: .activeTab(.note)))
        #expect(palettes.palette(for: .frame) == palettes.frame)
        // The window really gives the panel of a view that palette, and the Kanban and the calendar read it.
        let detail = try String(
            contentsOf: Self.repoRoot.appendingPathComponent("Apps/Note62-macOS/NoteDetailView.swift"),
            encoding: .utf8)
        #expect(detail.contains(".environment(\\.chrome, palettes.palette(for: .viewPanel))"))
        for file in ["ViewKanbanView.swift", "ViewCalendarView.swift"] {
            let source = try String(
                contentsOf: Self.repoRoot.appendingPathComponent("Apps/Note62-macOS/" + file), encoding: .utf8)
            #expect(source.contains("@Environment(\\.chrome)"), "\(file)")
            #expect(source.contains("chrome.background"), "\(file)")
        }
    }

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    @Test func contentThatFollowsTheAppKeepsItsTabInTheFrame() {
        let palettes = darkFrameLightPage()
        for content in [ColumnContent.attachment] {
            #expect(palettes.palette(for: .activeTab(content)) == palettes.frame)
            #expect(palettes.palette(for: .noteBar(content)) == palettes.frame)
        }
    }

    @Test func everythingIsTheSameWhenTheSurfaceFollowsTheApp() {
        for theme in Theme.builtIn {
            for appearance in Appearance.allCases where theme.supports(appearance) {
                let active = ActiveTheme(theme: theme, appearance: appearance, accent: nil, options: [:])
                let palettes = WindowPalettes(app: active, surface: active)
                #expect(palettes.page == palettes.frame)
                // The active tab may paint its own background (the card of the Modern theme), so it is compared to the
                // frame scoped to the tab, not to the bare frame: what the content is does not matter here.
                let tab = palettes.frame.scoped(to: .activeTab, over: palettes.frame)
                for content in [ColumnContent.note, .tasks, .view, .attachment] {
                    #expect(palettes.palette(for: .activeTab(content)) == tab, "\(theme.id) \(appearance)")
                }
                #expect(palettes.palette(for: .taskList) == palettes.frame)
            }
        }
    }

    @Test func textOnThePageIsReadable() {
        // The text, the muted text (breadcrumbs, close icon) and the marker (task squares) on the page background.
        for theme in Theme.builtIn {
            let active = ActiveTheme(theme: theme, appearance: .light, accent: nil, options: [:])
            let dark = ActiveTheme(theme: theme, appearance: .dark, accent: nil, options: [:])
            guard theme.supports(.light), theme.supports(.dark) else { continue }
            let palettes = WindowPalettes(app: dark, surface: active)
            let page = palettes.palette(for: .taskList)
            let resolved = theme.resolved(.light)
            #expect(resolved != nil)
            guard let resolved else { continue }
            #expect(Contrast.ratio(resolved[.text], resolved[.background]) >= 4.5)
            #expect(Contrast.ratio(resolved[.textMuted], resolved[.background]) >= 4.5)
            #expect(page.text == resolved[.text].color)
            #expect(page.muted == resolved[.textMuted].color)
        }
    }
}
