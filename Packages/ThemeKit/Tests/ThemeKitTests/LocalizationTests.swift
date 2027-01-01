import Foundation
import Testing

@testable import ThemeKit

@Test func everyBuiltInTextHasEveryTranslation() {
    #expect(Set(ThemeText.languages).isSuperset(of: ["en", "cs"]))
    for theme in Theme.builtIn {
        for language in ThemeText.languages {
            let name = theme.localizedName(languages: [language])
            #expect(!name.hasPrefix("theme."), "\(theme.id) \(language)")
        }
    }
    #expect(Theme.highContrast.localizedName(languages: ["cs"]) == "Vysoký kontrast")
    #expect(Theme.note62.localizedName(languages: ["cs"]) == "Výchozí")
    #expect(Theme.note62.localizedName(languages: ["en"]) == "Default")
}

/// Default and High contrast say what they are, so they are translated; the others are cities, whose name is the same
/// in every language (#1676). The ids are from before the names: they hold the choice of the person.
@Test func theThemesAreNamedAfterCities() {
    let cities = [
        "paper": "Kyoto", "studio": "Berlin", "ocean": "Lisbon", "copenhagen": "Copenhagen", "rio": "Rio",
        "boston": "Boston", "marrakesh": "Marrakesh", "prague": "Prague", "reykjavik": "Reykjavik",
    ]
    #expect(
        Theme.builtIn.map(\.id) == [
            "note62", "high-contrast", "studio", "boston", "copenhagen", "paper", "ocean", "marrakesh", "prague",
            "reykjavik", "rio",
        ])
    for theme in Theme.builtIn {
        let names = Set(ThemeText.languages.map { theme.localizedName(languages: [$0]) })
        if let city = cities[theme.id] {
            #expect(names == [city] && theme.name == city, "\(theme.id) \(names)")
        } else {
            #expect(names.count == ThemeText.languages.count, "\(theme.id) \(names)")
        }
    }
}

@Test func userThemeTextsStayLiteral() throws {
    let theme = try Theme(
        json: themeJSON(
            id: "paper",
            extra:
                ##""options": [{"id": "a", "label": "theme.option.custom", "type": "toggle", "default": true}]"##))
    #expect(theme.options.first?.label == .literal("theme.option.custom"))
    #expect(theme.options.first?.label.resolved(languages: ["cs"]) == "theme.option.custom")
    // A user theme named like a built-in one keeps its own name.
    #expect(theme.localizedName(languages: ["cs"]) == "Test")
}

@Test func userSelectChoiceLabelsStayLiteral() throws {
    let json =
        ##"{"id": "m", "label": "M", "type": "select", "choices": [{"id": "a", "label": "Ahoj"}], "default": "a"}"##
    let theme = try Theme(json: themeJSON(extra: "\"options\": [\(json)]"))
    guard case .select(let choices, _)? = theme.options.first?.kind else {
        Issue.record("expected a select option")
        return
    }
    #expect(choices.first?.label == .literal("Ahoj"))
}
