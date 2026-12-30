import Foundation

/// A language of the app, for the texts that are written in code because they go into a vault or need no catalog: the
/// folders of the PARA template, the name of the quick note, the texts of `AGENTS.md`, the language menu.
///
/// A language is added here and nowhere else (docs/09, "Jazyk aplikace"). The compiler then asks for its texts at
/// every ``text(en:cs:)``, the tests for its table of typed dates and its plural forms, and
/// `scripts/check-package-strings.py`, which reads the cases of this file, for its texts in the catalogs and tables.
public enum TextLanguage: String, CaseIterable, Sendable {
    /// The source language and the fallback for a language the app does not have.
    case english = "en"
    case czech = "cs"

    /// The language of a localization or a BCP 47 tag (`cs`, `cs-CZ`); English for anything else.
    public init(code: String?) {
        let base = code?.split(whereSeparator: { $0 == "-" || $0 == "_" }).first?.lowercased()
        self = base.flatMap(TextLanguage.init(rawValue:)) ?? .english
    }

    /// The name of the language in the language itself, so that it can be found from any other.
    public var nativeName: String { text(en: "English", cs: "Čeština") }

    /// The text for this language. A new language is a new parameter, so no text can be forgotten.
    public func text(en: String, cs: String) -> String {
        switch self {
        case .english: en
        case .czech: cs
        }
    }
}
