import Foundation
import VaultKit

extension TextLanguage {
    /// The language the app runs in.
    public static var ofApp: TextLanguage { TextLanguage(code: Bundle.main.preferredLocalizations.first) }
}

/// Which localization of the app the language of the system resolves to.
public enum SystemLanguage {
    /// The first of `available` that matches the `preferred` languages of the system (BCP 47 tags, best first); when
    /// none does, the development localization of the app (`development`, else English).
    public static func localization(
        preferred: [String], available: [String], development: String?
    ) -> String {
        let candidates = available.filter { $0 != "Base" }
        return Bundle.preferredLocalizations(from: candidates, forPreferences: preferred).first(where: {
            matches($0, preferred: preferred)
        }) ?? development ?? "en"
    }

    /// Whether any preferred language is `localization` or a regional variant of it (`cs-CZ` for `cs`).
    private static func matches(_ localization: String, preferred: [String]) -> Bool {
        let base = localization.split(separator: "-").first.map(String.init)?.lowercased() ?? localization
        return preferred.contains { $0.split(separator: "-").first.map { String($0).lowercased() } == base }
    }
}
