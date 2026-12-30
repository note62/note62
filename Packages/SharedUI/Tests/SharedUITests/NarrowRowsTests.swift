#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
import ThemeKit

@testable import SharedUI

/// What the views of a hosted row reported.
@MainActor private final class RowLog {
    var level: Int?
    var appearances = 0
    var widths: [String: CGFloat] = [:]
    var tops: [String: CGFloat] = [:]
}

/// The rows of the Mac app that are narrow for long texts (#1566): the bar of a view, the buttons of the popover of
/// the synchronization and the choice in the window of the conflicts.
@MainActor
@Suite struct NarrowRowsTests {
    private let palette = ThemePalette(ActiveTheme(theme: .note62, appearance: .light, accent: nil, options: [:]))

    /// The view laid out in a width, without a window.
    private func host(_ view: some View, width: CGFloat) -> NSHostingView<AnyView> {
        let host = NSHostingView(rootView: AnyView(view.environment(\.themePalette, palette)))
        lay(host, width: width)
        return host
    }

    private func lay(_ host: NSView, width: CGFloat) {
        host.frame = CGRect(x: 0, y: 0, width: width, height: 200)
        for _ in 0..<3 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    private func button(_ title: String, _ log: RowLog) -> some View {
        Button {
        } label: {
            Text(verbatim: title)
                .onGeometryChange(
                    for: CGRect.self, of: { $0.frame(in: .global) },
                    action: {
                        log.widths[title] = $0.width
                        log.tops[title] = $0.minY
                    })
        }
        .buttonStyle(AppButtonStyle(.secondary, palette: palette))
    }

    private func natural(_ title: String) -> CGFloat {
        (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width
    }

    // MARK: - Levels

    @Test func theFirstLevelThatFitsIsTaken() {
        let widths: [Int: CGFloat] = [0: 500, 1: 300]
        #expect(LevelRow<EmptyView>.level(room: nil, widths: [:], levels: 3) == 0)
        #expect(LevelRow<EmptyView>.level(room: 500, widths: widths, levels: 3) == 0)
        #expect(LevelRow<EmptyView>.level(room: 499, widths: widths, levels: 3) == 1)
        #expect(LevelRow<EmptyView>.level(room: 200, widths: widths, levels: 3) == 2)
    }

    @Test func theRowSaysLessWhenItIsNarrowAndStaysTheSameView() {
        let log = RowLog()
        let row = LevelRow(levels: 3) { level, isMeasured in
            Color.clear.frame(width: [400, 250, 100][level], height: 20)
                .onAppear { if !isMeasured { log.appearances += 1 } }
                .onChange(of: level, initial: true) { if !isMeasured { log.level = level } }
        }
        let host = host(row, width: 600)
        #expect(log.level == 0)
        lay(host, width: 300)
        #expect(log.level == 1)
        lay(host, width: 150)
        #expect(log.level == 2)
        lay(host, width: 600)
        #expect(log.level == 0)
        #expect(log.appearances == 1)
    }

    // MARK: - Buttons

    private func rows(_ titles: [String], _ log: RowLog) -> some View {
        ButtonRows {
            button(titles[0], log)
        } main: {
            button(titles[1], log)
            button(titles[2], log)
        }
        .padding(16)
        .frame(width: 330)
    }

    @Test func buttonsThatFitStayInOneRow() {
        let log = RowLog()
        _ = host(rows(["Settings…", "Sync Anyway", "Sync Now"], log), width: 330)
        #expect(Set(log.tops.values).count == 1)
    }

    /// The main buttons share a row in Czech; in the long language they do not fit next to each other either.
    @Test(arguments: [
        (["Nastavení…", "Přesto synchronizovat", "Synchronizovat teď"], true),
        (["Settings…", "Synchronize Anyway", "Sync Now"].map(LongLanguage.text), false),
    ])
    func longButtonsGoIntoMoreRowsAndAreWhole(titles: [String], mainShareARow: Bool) throws {
        let log = RowLog()
        _ = host(rows(titles, log), width: 330)
        let tops = try titles.map { try #require(log.tops[$0]) }
        #expect((tops[1] == tops[2]) == mainShareARow)
        #expect(tops[1] <= tops[2])
        #expect(tops[0] > tops[2])
        for title in titles { #expect(try #require(log.widths[title]) >= natural(title) - 1, "\(title)") }
    }

    /// The narrowest window of the conflicts leaves 549 points for the choice.
    @Test(arguments: [
        ["Ponechat obě", "Ponechat vzdálené", "Ponechat moje"],
        ["Keep Both", "Keep Remote", "Keep Mine"].map(LongLanguage.text),
    ])
    func theChoiceOfAConflictIsWhole(titles: [String]) throws {
        let log = RowLog()
        let text = "Vyberte verzi, kterou ponechat. Verze, kterou neponecháte, zůstane v historii."
        let row = TextAndButtons {
            Text(verbatim: text).font(.callout).lineLimit(2)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }, action: { log.widths["text"] = $0 })
        } buttons: {
            ForEach(titles, id: \.self) { button($0, log) }
        }
        _ = host(row.padding(.horizontal, 18), width: 549)
        for title in titles { #expect(try #require(log.widths[title]) >= natural(title) - 1, "\(title)") }
        #expect(try #require(log.widths["text"]) > 80)
    }
}
#endif
