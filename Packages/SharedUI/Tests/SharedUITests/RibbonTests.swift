import AppKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The setting, the names and the measures of the ribbon (#1230). No window is opened.
@Suite struct RibbonTests {
    @Test func labelsAreShownByDefault() {
        let store = TestDefaults()
        #expect(RibbonLabels.isShown(store.defaults))
    }

    @Test(arguments: [false, true]) func theChoiceIsRemembered(shown: Bool) {
        let store = TestDefaults()
        store.defaults.set(shown, forKey: RibbonLabels.storageKey)
        #expect(RibbonLabels.isShown(store.defaults) == shown)
    }

    @Test func theMeasuresFollowTheWidth() {
        let icons = RibbonMetrics(showsLabels: false, style: .standard)
        #expect(icons.width == 40)
        #expect(icons.sidebarHeaderLeading == 30)
        #expect(icons.tabBarLeading == 44)
        #expect(icons.windowMinWidth == 760)

        let labeled = RibbonMetrics(showsLabels: true, style: .standard)
        #expect(labeled.width == 64)
        #expect(labeled.sidebarHeaderLeading == 6)
        #expect(labeled.tabBarLeading == 20)
        #expect(labeled.windowMinWidth == 784)
    }

    /// Every label is in the catalog of the Mac app in every language, and fits on one line. English and
    /// Czech fit in full size; a longer language may be drawn smaller, by 15 % at most (docs/09).
    @Test(arguments: RibbonItem.allCases) func labelsFitInEveryLanguage(item: RibbonItem) throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Apps/Note62-macOS/Localizable.xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: Any])
        let entry = try #require(strings[item.labelKey] as? [String: Any])
        let localizations = try #require(entry["localizations"] as? [String: Any])

        for language in TextLanguage.allCases.map(\.rawValue) {
            let localization = try #require(localizations[language] as? [String: Any])
            let unit = try #require(localization["stringUnit"] as? [String: Any])
            let text = try #require(unit["value"] as? String)
            // The selected label is the widest one.
            let ribbon = RibbonMetrics(showsLabels: true, style: .standard)
            let font = NSFont.systemFont(ofSize: ribbon.labelSize, weight: .semibold)
            let width = (text as NSString).size(withAttributes: [.font: font]).width
            let scale = ["en", "cs"].contains(language) ? 1 : 0.85
            #expect(width * scale <= ribbon.itemSize.width, "\(language): \(text)")
        }
    }
}
