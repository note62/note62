#if canImport(AppKit)
import AppKit
import Testing

@testable import SharedUI

/// An artificially long language (#1566): the English texts 40 % longer, short ones by three letters at least, as
/// German or French can be. It exists in the tests only and is not a case of `TextLanguage`, so no app can show it.
enum LongLanguage {
    static func text(_ english: String) -> String {
        let end = english.lastIndex(where: \.isLetter).map(english.index(after:)) ?? english.endIndex
        let count = max(3, (english.count * 2 + 4) / 5)
        let extra = String(repeating: "aneriogeistlumo", count: count / 15 + 1).prefix(count)
        return String(english[..<end]) + extra + String(english[end...])
    }
}

/// The narrowest labels of the apps in the long language. They are on one line and shrink at most to
/// `minimumScaleFactor`; a label longer than that is cut.
@Suite struct LongLanguageTests {
    @Test func textsAreLongerAndKeepTheirEnd() {
        #expect(LongLanguage.text("Tag") == "Tagane")
        #expect(LongLanguage.text("Save As…") == "Save Asaner…")
        #expect(LongLanguage.text(String(repeating: "a", count: 100)).count == 140)
    }

    /// The English text of a key in the catalog of an app.
    private func english(_ key: String, app: String) throws -> String {
        try #require(try texts(key, app: app)["en"])
    }

    /// The texts of a key in the catalog of an app by their language.
    private func texts(_ key: String, app: String) throws -> [String: String] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Apps/Note62-\(app)/Localizable.xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: [String: Any]])
        let localizations = try #require(strings[key]?["localizations"] as? [String: [String: Any]])
        // A text that is its own key may have no English entry.
        return localizations.compactMapValues { ($0["stringUnit"] as? [String: Any])?["value"] as? String }
            .merging(["en": key]) { text, _ in text }
    }

    private func width(_ text: String, size: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: size, weight: .semibold)
        return (text as NSString).size(withAttributes: [.font: font]).width
    }

    /// The ribbon of the Mac app (`RibbonView`, scale 0.8).
    @Test(arguments: RibbonItem.allCases) func theRibbonHoldsLongLabels(item: RibbonItem) throws {
        let text = LongLanguage.text(try english(item.labelKey, app: "macOS"))
        let ribbon = RibbonMetrics(showsLabels: true, style: .standard)
        #expect(
            width(text, size: ribbon.labelSize) * ribbon.labelMinimumScale <= ribbon.itemSize.width, "\(text)")
    }

    /// The bottom bar of the iPhone with five places and More at 375 pt (`PlaceBar`: 4 pt at each side, a tile with 2 pt
    /// at each side, scale 0.7).
    @Test(arguments: [
        "Home", "Today", "Notes", "Tasks", "Journals", "Favorites", "Recent", "Tags", "Views", "Search", "More",
    ])
    func theBottomBarHoldsSixLabels(key: String) throws {
        let tile = (375.0 - 8) / 6 - 4
        let texts = try texts(key, app: "iOS")
        #expect(Set(texts.keys).isSuperset(of: ["cs", "de", "en", "es", "fr"]))
        for (language, text) in texts {
            #expect(width(text, size: 11) * 0.7 <= tile, "\(language): \(text)")
        }
        let long = LongLanguage.text(try english(key, app: "iOS"))
        #expect(width(long, size: 11) * 0.7 <= tile, "\(long)")
    }

    /// The rail of the iPad (`TabletRail`, scale 0.7).
    @Test(arguments: RailItem.allCases) func theRailHoldsLongLabels(item: RailItem) throws {
        let text = LongLanguage.text(try english(item.labelKey, app: "iOS"))
        #expect(width(text, size: 11) * 0.7 <= TabletRailMetrics.labeledWidth - 4, "\(text)")
    }
}
#endif
