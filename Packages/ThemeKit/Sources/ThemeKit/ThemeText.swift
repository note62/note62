import Foundation

/// A user-visible text of a theme. Texts of user themes are literal (whatever the author wrote); texts of the
/// built-in themes are keys into the package's localization (`Localizable.strings`, see ``languages``).
public enum ThemeText: Sendable, Equatable {
    case literal(String)
    case localized(key: String)

    /// The languages the package is translated into.
    static var languages: [String] { Bundle.module.localizations }

    /// The text for the first of `languages` (BCP 47 tags such as `cs` or `cs-CZ`) that the package is
    /// translated into, otherwise English. A literal is returned unchanged.
    public func resolved(languages: [String] = Locale.preferredLanguages) -> String {
        switch self {
        case .literal(let text):
            return text
        case .localized(let key):
            return ThemeText.lookup(key, languages: languages)
        }
    }

    static func formatted(_ key: String, _ arguments: [String], languages: [String]) -> String {
        let format = lookup(key, languages: languages)
        return arguments.isEmpty ? format : String(format: format, arguments: arguments)
    }

    static func lookup(_ key: String, languages: [String]) -> String {
        for language in languages + ["en"] {
            let code = String(language.split(separator: "-").first ?? "").lowercased()
            if let path = Bundle.module.path(forResource: code, ofType: "lproj"), let bundle = Bundle(path: path) {
                return bundle.localizedString(forKey: key, value: key, table: nil)
            }
        }
        return key
    }
}
