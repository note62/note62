import Foundation
import Testing

@testable import SharedUI

/// The title of the Settings window (docs/09, #880): in the list on the left, in the line of the window buttons;
/// the pane on the right has none. The window itself cannot be opened in a test, so the numbers of the layout are
/// checked and the source of the view is read.
@Suite("Titulek okna Nastavení")
struct SettingsWindowTitleTests {
    private static func source(_ name: String) throws -> String {
        let url = ControlRulesSourceTests.repositoryRoot.appendingPathComponent("Apps/Note62-macOS/\(name)")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The part of the view between the start of `member` and the next member that starts with `private var`/`func`.
    private static func body(of member: String, in text: String) throws -> String {
        let start = try #require(text.range(of: member))
        let rest = text[start.upperBound...]
        let end = rest.range(of: "\n    private var ")?.lowerBound ?? rest.range(of: "\n    @ViewBuilder")?.lowerBound
        return String(rest[..<(end ?? rest.endIndex)])
    }

    @Test func theTitleStartsRightBehindTheGreenButtonAndFitsTheList() {
        let layout = SettingsWindowLayout.self
        #expect(layout.buttonsTrailing == 72)
        #expect(layout.titleLeading - layout.buttonsTrailing == layout.titleGap)
        #expect((12...16).contains(layout.titleGap))
        #expect((15...17).contains(layout.titleSize))
        // "Nastavení" at the title size is about 6 pt per point of size wide: it has to end inside the list.
        #expect(layout.titleLeading + layout.titleSize * 6 < SettingsViewWidth.sidebar)
    }

    @Test func theTitleIsCentredOnTheWindowButtons() {
        #expect(SettingsWindowLayout.middle == SettingsWindowLayout.barHeight / 2)
        #expect(SettingsWindowLayout.barHeight > SettingsWindowLayout.buttonDiameter)
    }

    @Test func theTitleIsInTheListAndThePaneHasNone() throws {
        let text = try Self.source("SettingsView.swift")
        #expect(text.components(separatedBy: "Text(\"Settings\")").count == 2, "exactly one title")
        let sidebar = try Self.body(of: "private var sidebar", in: text)
        #expect(sidebar.contains("titleRow"))
        let titleRow = try Self.body(of: "private var titleRow", in: text)
        #expect(titleRow.contains("Text(\"Settings\")"))
        #expect(titleRow.contains("SettingsWindowLayout.titleLeading"))
        #expect(titleRow.contains("SettingsWindowLayout.barHeight"))
        #expect(titleRow.contains("WindowDragArea()"))
        let body = try Self.body(of: "var body: some View", in: text)
        let paneStart = try #require(body.range(of: "VStack(spacing: 0) {"))
        let pane = String(body[paneStart.lowerBound...])
        #expect(pane.contains("paneTopEdge") && !pane.contains("Text(\"Settings\")") && !pane.contains("titleRow"))
        let edge = try Self.body(of: "private var paneTopEdge", in: text)
        #expect(edge.contains("WindowDragArea()") && edge.contains("paneTopInset"))
    }

    @Test func theWindowTitleStaysTheLocalizedName() throws {
        let sizing = try Self.source("SettingsWindowSizing.swift")
        #expect(sizing.contains("window.title = title"))
        let view = try Self.source("SettingsView.swift")
        #expect(view.contains("title: String(localized: \"Settings\")"))
        let catalog = try Self.source("Localizable.xcstrings")
        let entry = try #require(catalog.range(of: "\"Settings\": {"))
        #expect(catalog[entry.upperBound...].prefix(400).contains("\"value\": \"Nastavení\""))
    }
}

/// The width of the list, kept in the view (`SettingsView.sidebarWidth`); the test reads it from the source.
private enum SettingsViewWidth {
    static var sidebar: CGFloat {
        let url = ControlRulesSourceTests.repositoryRoot.appendingPathComponent("Apps/Note62-macOS/SettingsView.swift")
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        guard let range = text.range(of: "static let sidebarWidth: CGFloat = "),
            let value = Double(text[range.upperBound...].prefix { $0.isNumber })
        else { return 0 }
        return CGFloat(value)
    }
}
