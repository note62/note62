import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The texts with a count in the catalogs of the apps (the words of SharedUI live there): every one has the plural
/// forms of both languages, and the form that CLDR picks for 1, 2, 5 and 21 reads correctly.
@Suite struct PluralCatalogTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private static func catalog(_ app: String) throws -> [String: Any] {
        let url = root.appendingPathComponent("Apps/\(app)/Localizable.xcstrings")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        return try #require(object?["strings"] as? [String: Any])
    }

    /// The plural forms of a language: straight under the localization, or inside a substitution.
    private static func forms(_ entry: [String: Any], _ language: String) -> [String: String]? {
        guard let localization = (entry["localizations"] as? [String: Any])?[language] as? [String: Any] else {
            return nil
        }
        var plural = (localization["variations"] as? [String: Any])?["plural"] as? [String: Any]
        if plural == nil {
            let substitutions = (localization["substitutions"] as? [String: Any])?.values.first as? [String: Any]
            plural = (substitutions?["variations"] as? [String: Any])?["plural"] as? [String: Any]
        }
        guard let plural else { return nil }
        return plural.compactMapValues {
            (($0 as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
        }
    }

    /// The CLDR cardinal category of an integer.
    private static func category(_ n: Int, _ language: String) -> String {
        if n == 1 { return "one" }
        if language == "cs", (2...4).contains(n) { return "few" }
        return "other"
    }

    /// Key: the texts with a count; value: what they say for 1, 2, 5 and 21 in Czech and in English.
    private static let expectations: [String: (cs: [String], en: [String])] = [
        "%lld notes": (
            ["1 poznámka", "2 poznámky", "5 poznámek", "21 poznámek"],
            ["1 note", "2 notes", "5 notes", "21 notes"]
        ),
        "%lld words": (
            ["1 slovo", "2 slova", "5 slov", "21 slov"],
            ["1 word", "2 words", "5 words", "21 words"]
        ),
        "%lld weeks": (
            ["1 týden", "2 týdny", "5 týdnů", "21 týdnů"],
            ["1 week", "2 weeks", "5 weeks", "21 weeks"]
        ),
        "%lld months": (
            ["1 měsíc", "2 měsíce", "5 měsíců", "21 měsíců"],
            ["1 month", "2 months", "5 months", "21 months"]
        ),
        "and %lld more": (
            ["a další 1", "a další 2", "a dalších 5", "a dalších 21"],
            ["and 1 more", "and 2 more", "and 5 more", "and 21 more"]
        ),
        "Items stay here for %lld days, then they are deleted for good.": (
            [
                "Položky zůstanou v koši 1 den, pak se smažou natrvalo.",
                "Položky zůstanou v koši 2 dny, pak se smažou natrvalo.",
                "Položky zůstanou v koši 5 dní, pak se smažou natrvalo.",
                "Položky zůstanou v koši 21 dní, pak se smažou natrvalo.",
            ],
            [
                "Items stay here for 1 day, then they are deleted for good.",
                "Items stay here for 2 days, then they are deleted for good.",
                "Items stay here for 5 days, then they are deleted for good.",
                "Items stay here for 21 days, then they are deleted for good.",
            ]
        ),
        "%lld tokens in this conversation": (
            [
                "1 token v této konverzaci", "2 tokeny v této konverzaci", "5 tokenů v této konverzaci",
                "21 tokenů v této konverzaci",
            ],
            [
                "1 token in this conversation", "2 tokens in this conversation", "5 tokens in this conversation",
                "21 tokens in this conversation",
            ]
        ),
        "Selection · %lld characters": (
            ["Výběr · 1 znak", "Výběr · 2 znaky", "Výběr · 5 znaků", "Výběr · 21 znaků"],
            [
                "Selection · 1 character", "Selection · 2 characters", "Selection · 5 characters",
                "Selection · 21 characters",
            ]
        ),
    ]

    private static let counts = [1, 2, 5, 21]

    /// The plural forms a text needs in a language (CLDR). A new language is asked for here by the compiler.
    private static func categories(_ language: TextLanguage) -> Set<String> {
        switch language {
        case .english: ["one", "other"]
        case .czech: ["one", "few", "many", "other"]
        case .german: ["one", "other"]
        case .spanish, .french: ["one", "many", "other"]
        }
    }

    /// A text with plural forms has all of them in every language of the app.
    @Test(arguments: ["Note62-macOS", "Note62-iOS"])
    func pluralFormsAreCompleteInEveryLanguage(app: String) throws {
        var checked = 0
        for (key, value) in try Self.catalog(app) {
            guard let entry = value as? [String: Any], Self.forms(entry, "en") != nil else { continue }
            for language in TextLanguage.allCases {
                let forms = Self.forms(entry, language.rawValue).map { Set($0.keys) }
                #expect(forms == Self.categories(language), "\(key) in \(language) of \(app)")
            }
            checked += 1
        }
        #expect(checked > 40)
    }

    @Test(arguments: ["Note62-macOS", "Note62-iOS"])
    func textsWithACountReadCorrectly(app: String) throws {
        let strings = try Self.catalog(app)
        for (key, expected) in Self.expectations {
            let entry = try #require(strings[key] as? [String: Any], "\(key) is missing in \(app)")
            for (language, texts) in [("cs", expected.cs), ("en", expected.en)] {
                let forms = try #require(Self.forms(entry, language), "\(key) has no plural forms in \(language)")
                let wanted: Set = language == "cs" ? ["one", "few", "many", "other"] : ["one", "other"]
                #expect(Set(forms.keys) == wanted, "\(key) in \(language)")
                for (count, text) in zip(Self.counts, texts) {
                    let form = try #require(forms[Self.category(count, language)])
                    #expect(form.replacingOccurrences(of: "%lld", with: String(count)) == text, "\(key) for \(count)")
                }
            }
        }
    }

    /// The words of the actions on a selection of several items live in the catalog of the Mac app only.
    @Test func theTextsOfTheActionsOnASelectionReadCorrectly() throws {
        let strings = try Self.catalog("Note62-macOS")
        let expected: [String: (cs: [String], en: [String])] = [
            "%lld items moved to the trash": (
                ["1 položka v koši", "2 položky v koši", "5 položek v koši", "21 položek v koši"],
                [
                    "1 item moved to the trash", "2 items moved to the trash", "5 items moved to the trash",
                    "21 items moved to the trash",
                ]
            ),
            "Move %lld items to the trash?": (
                [
                    "Přesunout 1 položku do koše?", "Přesunout 2 položky do koše?", "Přesunout 5 položek do koše?",
                    "Přesunout 21 položek do koše?",
                ],
                [
                    "Move 1 item to the trash?", "Move 2 items to the trash?", "Move 5 items to the trash?",
                    "Move 21 items to the trash?",
                ]
            ),
        ]
        for (key, texts) in expected {
            let entry = try #require(strings[key] as? [String: Any], "\(key) is missing")
            for (language, wanted) in [("cs", texts.cs), ("en", texts.en)] {
                let forms = try #require(Self.forms(entry, language))
                for (count, text) in zip(Self.counts, wanted) {
                    let form = try #require(forms[Self.category(count, language)])
                    #expect(form.replacingOccurrences(of: "%lld", with: String(count)) == text, "\(key) for \(count)")
                }
            }
        }
    }

    @Test(arguments: ["Note62-macOS", "Note62-iOS"])
    func theContextOfASelectionHasPluralFormsInASubstitution(app: String) throws {
        let entry = try #require(
            try Self.catalog(app)["Context: %@, selection of %lld characters"] as? [String: Any])
        let cs = try #require(Self.forms(entry, "cs"))
        #expect(Set(cs.keys) == ["one", "few", "many", "other"])
        #expect(cs["one"] == "%lld znaku")
        #expect(cs["few"] == "%lld znacích")
        let en = try #require(Self.forms(entry, "en"))
        #expect(en["one"] == "%lld character")
        #expect(en["other"] == "%lld characters")
    }

    /// The Czech texts about the images and files of a message are written for two to four of them ("nejvýše 4
    /// obrázky"). Another limit needs other words there.
    @Test func theLimitsOfAMessageFitTheirCzechTexts() {
        #expect((2...4).contains(AgentImage.maxCount))
        #expect((2...4).contains(AgentFile.maxCount))
    }

    @Test func theLimitsAreWrittenByTheFormatterNotTyped() {
        // 256 MiB: the binary style names it "256 MB", the count is not a typed constant.
        let message = VaultSession.tooLargeMessage()
        #expect(message.contains("256"))
        #expect(!message.contains("268"))
        #expect(VaultSession.tooLargeMessage(limit: 10 * 1024 * 1024).contains("10"))
    }

    @Test func aMessageOverTheLimitNamesItWithTheFormatter() {
        let text = ACPError.lineTooLong(8 * 1024 * 1024).panelText
        #expect(text.contains("8"))
        #expect(!text.contains("bytes"))
        #expect(ACPError.promptInProgress.panelText == ACPError.promptInProgress.description)
    }
}
