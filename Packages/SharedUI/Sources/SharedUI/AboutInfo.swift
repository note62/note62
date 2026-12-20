import Foundation

/// The data of the "About Note62" window (docs/09), read from the `Info.plist` of the app. Pure composition of the
/// texts, so it is tested without a GUI; the window only shows the result.
public struct AboutInfo: Sendable, Equatable {
    /// The copyright line used when the `Info.plist` has none.
    public static let fallbackCopyright = "Copyright © 2026 Jiří Václavovič"
    /// The address of the website of the project opened by the "Website" item of the app menu.
    public static let websiteURL = URL(string: "https://note62.com")!

    /// The address of the Note62 License in the repository, opened by the "License" item of the Help menu.
    public static let licenseURL = URL(string: "https://github.com/note62/note62/blob/main/LICENSE")!

    public let version: String?
    public let build: String?
    public let copyright: String

    public init(version: String?, build: String?, copyright: String?) {
        self.version = Self.clean(version)
        self.build = Self.clean(build)
        self.copyright = Self.clean(copyright) ?? Self.fallbackCopyright
    }

    /// Reads `CFBundleShortVersionString`, `CFBundleVersion` and `NSHumanReadableCopyright`.
    public init(infoDictionary: [String: Any]?) {
        self.init(
            version: infoDictionary?["CFBundleShortVersionString"] as? String,
            build: infoDictionary?["CFBundleVersion"] as? String,
            copyright: infoDictionary?["NSHumanReadableCopyright"] as? String)
    }

    /// The line under the name: "Version 0.1.0 (42)"; the build is left out when it is missing or the same.
    public var versionLine: String {
        switch (version, build) {
        case (let version?, let build?) where build != version:
            String(localized: "Version \(version) (\(build))")
        case (let version?, _):
            String(localized: "Version \(version)")
        case (nil, let build?):
            String(localized: "Build \(build)")
        case (nil, nil):
            String(localized: "Version unknown")
        }
    }

    private static func clean(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        // An unexpanded build setting reference means the value was never defined.
        return trimmed.hasPrefix("$(") ? nil : trimmed
    }
}
