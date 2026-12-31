import Foundation

/// A language of the app, for the texts that are written in code because they go into a vault or need no catalog: the
/// folders of the PARA template, the name of the quick note, the texts of `AGENTS.md`, the language menu.
///
/// A language is added here and nowhere else (docs/09, "Jazyk aplikace"). The compiler then asks for its texts at
/// every ``text(en:cs:de:es:fr:)``, the tests for its table of typed dates and its plural forms, and
/// `scripts/check-package-strings.py`, which reads this file, for its texts in the catalogs and tables. A case alone
/// is only prepared: the app has the languages in ``allCases``.
public enum TextLanguage: String, CaseIterable, Sendable {
    /// The source language and the fallback for a language the app does not have.
    case english = "en"
    case czech = "cs"
    case german = "de"
    case spanish = "es"
    case french = "fr"

    /// The languages of the app, in the order of the language menu. The others have their texts in the code, but
    /// nothing offers or chooses them until they are here (docs/24).
    public static let allCases: [TextLanguage] = [.english, .czech, .german, .spanish, .french]

    /// The language of a localization or a BCP 47 tag (`cs`, `cs-CZ`); English for one the app does not have.
    public init(code: String?) {
        let base = code?.split(whereSeparator: { $0 == "-" || $0 == "_" }).first?.lowercased()
        self = Self.allCases.first { $0.rawValue == base } ?? .english
    }

    /// The name of the language in the language itself, so that it can be found from any other.
    public var nativeName: String { text(en: "English", cs: "Čeština", de: "Deutsch", es: "Español", fr: "Français") }

    /// The text for this language. A new language is a new parameter, so no text can be forgotten.
    public func text(en: String, cs: String, de: String, es: String, fr: String) -> String {
        switch self {
        case .english: en
        case .czech: cs
        case .german: de
        case .spanish: es
        case .french: fr
        }
    }

    /// The name of a file or a folder that the app makes in a vault: Czech in Czech, English in every other language.
    public func vaultName(en: String, cs: String) -> String { self == .czech ? cs : en }

    /// The word in the name of a conflict copy, `Note (conflict Mac 2026-12-10 1530).md`. Nothing looks for a copy by
    /// this word: devices in different languages share a vault, and older copies have the Czech word everywhere.
    public var conflictWord: String { vaultName(en: "conflict", cs: "konflikt") }
}
