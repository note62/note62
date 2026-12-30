import Foundation
import Testing

@testable import PreviewKit

/// "N more not shown" of a view block: the page picks the plural form (`Intl.PluralRules`, tested in Web/), so the
/// strings of both languages must carry every form the language needs and the page must be handed all of them.
@Suite struct PluralLabelsTests {
    private static func strings(_ language: String) throws -> [String: String] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/PreviewKit/Resources/\(language).lproj/Localizable.strings")
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        return try #require(plist as? [String: String])
    }

    @Test func czechHasEveryPluralFormOfTheCountOfHiddenRows() throws {
        let strings = try Self.strings("cs")
        #expect(strings["view.more"] == nil)
        #expect(strings["view.more.one"] == "%d další se nezobrazuje")
        #expect(strings["view.more.few"] == "%d další se nezobrazují")
        #expect(strings["view.more.many"] == "%d dalšího se nezobrazuje")
        #expect(strings["view.more.other"] == "%d dalších se nezobrazuje")
    }

    /// English uses only `one` and `other`; the other forms repeat `other` (every label needs a text of its own).
    @Test func englishHasTheSingularAndThePlural() throws {
        let strings = try Self.strings("en")
        #expect(strings["view.more"] == nil)
        #expect(strings["view.more.one"] == "%d more not shown")
        #expect(strings["view.more.other"] == "%d more not shown")
    }

    @Test func thePageIsHandedTheForms() {
        let labels = PreviewLabels.localized()
        for category in ["one", "few", "many", "other"] {
            #expect(labels["view.more.\(category)"]?.contains("%d") == true)
        }
    }

    @Test func pluralFormsAreChosenByTheLanguageOfTheTemplates() throws {
        let language = try #require(PreviewLabels.localized()["pluralLocale"])
        // A localization of the bundle, not the locale of dates (which may have another language or a region).
        #expect(Bundle.module.localizations.contains(language))
    }

    /// A language the preview does not have is shown in English, as in the rest of the app.
    @Test func englishIsTheFallbackLanguage() {
        #expect(Bundle.module.developmentLocalization == "en")
    }
}
