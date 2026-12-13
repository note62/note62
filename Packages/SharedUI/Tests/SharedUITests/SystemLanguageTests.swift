import Testing

@testable import SharedUI

@Suite struct SystemLanguageTests {
    private func resolve(_ preferred: [String]) -> String {
        SystemLanguage.localization(preferred: preferred, available: ["Base", "en", "cs"], development: "en")
    }

    @Test func aSupportedLanguageWins() {
        #expect(resolve(["cs-CZ", "en-US"]) == "cs")
        #expect(resolve(["en-GB"]) == "en")
    }

    @Test func theFirstSupportedPreferenceWinsOverAnUnsupportedFirstOne() {
        #expect(resolve(["de-DE", "cs-CZ", "en-US"]) == "cs")
    }

    @Test func noCommonLanguageGivesTheDevelopmentLocalization() {
        #expect(resolve(["de-DE", "fr-FR"]) == "en")
        #expect(
            SystemLanguage.localization(preferred: ["de"], available: ["cs", "en"], development: "cs") == "cs")
        #expect(SystemLanguage.localization(preferred: ["de"], available: [], development: nil) == "en")
    }
}
