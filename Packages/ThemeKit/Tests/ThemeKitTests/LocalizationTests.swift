import Foundation
import Testing

@testable import ThemeKit

@Test func builtInOptionLabelsAreTranslated() throws {
    let option = try #require(Theme.note62.options.first { $0.id == "tintedChrome" })
    #expect(option.label == .localized(key: "theme.option.tintedChrome"))
    #expect(option.label.resolved(languages: ["cs"]) == "Tónovaný rámec")
    #expect(option.label.resolved(languages: ["cs-CZ"]) == "Tónovaný rámec")
    #expect(option.label.resolved(languages: ["en-US"]) == "Tinted chrome")
    #expect(option.label.resolved(languages: ["de", "cs"]) == "Tónovaný rámec")
    #expect(option.label.resolved(languages: ["de"]) == "Tinted chrome")
    #expect(option.label.resolved(languages: []) == "Tinted chrome")
}

@Test func everyBuiltInTextHasBothTranslations() {
    for theme in Theme.builtIn {
        for language in ["cs", "en"] {
            let name = theme.localizedName(languages: [language])
            #expect(!name.hasPrefix("theme."), "\(theme.id) \(language)")
            for option in theme.options {
                let text = option.label.resolved(languages: [language])
                #expect(!text.hasPrefix("theme."), "\(theme.id).\(option.id) \(language)")
            }
        }
    }
    #expect(Theme.paper.localizedName(languages: ["cs"]) == "Papír")
    #expect(Theme.paper.localizedName(languages: ["en"]) == "Paper")
    #expect(Theme.highContrast.localizedName(languages: ["cs"]) == "Vysoký kontrast")
}

@Test func userThemeTextsStayLiteral() throws {
    let theme = try Theme(
        json: themeJSON(
            id: "paper",
            extra:
                ##""options": [{"id": "a", "label": "theme.option.boldFolders", "type": "toggle", "default": true}]"##))
    #expect(theme.options.first?.label == .literal("theme.option.boldFolders"))
    #expect(theme.options.first?.label.resolved(languages: ["cs"]) == "theme.option.boldFolders")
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
