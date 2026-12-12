import Foundation

/// When the update check of the direct Mac version (Sparkle, docs/11) may run. Pure decision logic, so it is tested
/// without Sparkle and without a GUI; the app target only wires the result to the updater.
public enum UpdaterPolicy {
    /// The key a build without a configured key ends up with: the Info.plist holds `$(SPARKLE_PUBLIC_ED_KEY)`
    /// unresolved or an empty string.
    private static func normalized(_ key: String?) -> String? {
        guard let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        // An unexpanded build setting reference means the build setting was never defined.
        if trimmed.hasPrefix("$(") { return nil }
        return trimmed
    }

    /// Whether the updater may start: only in the direct version and only with an EdDSA public key. Without the
    /// key Sparkle could not verify any update, so it must not run at all (and the menu item is disabled).
    public static func isEnabled(isDirectBuild: Bool, publicEDKey: String?) -> Bool {
        isDirectBuild && normalized(publicEDKey) != nil
    }

    /// Whether the feed URL is usable: an absolute `https` URL (Sparkle refuses plain `http` feeds by default).
    public static func isValidFeedURL(_ value: String?) -> Bool {
        guard let value, let url = URL(string: value), url.scheme?.lowercased() == "https" else { return false }
        return url.host?.isEmpty == false
    }
}
