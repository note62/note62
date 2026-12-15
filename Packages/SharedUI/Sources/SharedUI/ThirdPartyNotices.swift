import Foundation

/// The licenses of the works the app bundles (`THIRD_PARTY_NOTICES.md` in the root of the repository, copied into
/// the apps as a resource). Both apps show the text: Mac in the Licenses window, iOS in a sheet of the vault menu.
public enum ThirdPartyNotices {
    /// The name of the resource (without the extension).
    public static let resourceName = "THIRD_PARTY_NOTICES"

    /// The text of the file, or `nil` when the build does not carry it.
    public static func text(in bundle: Bundle = .main) -> String? {
        guard let url = bundle.url(forResource: resourceName, withExtension: "md") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}
