import Foundation

/// The licenses the app shows: the Note62 License (`LICENSE` in the root of the repository) first, then the licenses
/// of the works the app bundles (`THIRD_PARTY_NOTICES.md`). Both files are copied into the apps as resources. Both
/// apps show the text: Mac in the Licenses window, iOS in a sheet of the vault menu.
public enum ThirdPartyNotices {
    /// The name of the resource (without the extension).
    public static let resourceName = "THIRD_PARTY_NOTICES"

    /// The name of the resource that holds the Note62 License (no extension).
    public static let licenseResourceName = "LICENSE"

    /// The text of the third-party file, or `nil` when the build does not carry it.
    public static func text(in bundle: Bundle = .main) -> String? {
        guard let url = bundle.url(forResource: resourceName, withExtension: "md") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// The text of the Note62 License, or `nil` when the build does not carry it.
    public static func licenseText(in bundle: Bundle = .main) -> String? {
        guard let url = bundle.url(forResource: licenseResourceName, withExtension: nil) else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// What the license window shows: the Note62 License first, the third-party licenses below it. `nil` when the
    /// build carries neither file; a missing part is left out.
    public static func fullText(in bundle: Bundle = .main) -> String? {
        combine(license: licenseText(in: bundle), thirdParty: text(in: bundle))
    }

    /// Puts the Note62 License before the third-party licenses.
    static func combine(license: String?, thirdParty: String?) -> String? {
        let parts = [license, thirdParty].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: "\n\n---\n\n") + "\n"
    }
}
