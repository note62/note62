import Foundation

/// The shared container (App Group) of the app and its extensions (docs/11): where its identifier comes from, where
/// it is, and what is missing when there is none. Everything that shares files with an extension goes through here.
public enum SharedContainer {
    /// The key of the `Info.plist` (of the app and of every extension) that holds the App Group identifier. The value
    /// comes from a build setting, so that no team prefix is ever in the repository.
    public static let infoKey = "Note62AppGroup"

    /// Why there is no container.
    public enum Missing: Error, Equatable, Sendable {
        /// The build names no App Group (an unsigned build, tests, a platform without App Groups).
        case identifier
        /// The App Group is named, but the signature of the build does not give access to it.
        case access(group: String)
    }

    /// The App Group identifier in the `Info.plist` of `bundle`, `nil` when the build has none.
    public static func identifier(bundle: Bundle = .main) -> String? {
        let value = bundle.object(forInfoDictionaryKey: infoKey) as? String
        return value?.isEmpty == false ? value : nil
    }

    /// The folder of the container of `group`.
    public static func url(group: String?, fileManager: FileManager = .default) -> Result<URL, Missing> {
        guard let group, !group.isEmpty else { return .failure(.identifier) }
        #if canImport(Darwin)
        guard let url = fileManager.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            return .failure(.access(group: group))
        }
        return .success(url)
        #else
        return .failure(.identifier)
        #endif
    }

    /// The folder of the container of the running app or extension.
    public static func url(bundle: Bundle = .main) -> Result<URL, Missing> {
        url(group: identifier(bundle: bundle))
    }

    /// Writes `data` atomically. On the iPhone and the iPad the file cannot be read while the device is locked: what
    /// lies in the container is taken over while it is in use. With `untilFirstUnlock` it can be read while locked
    /// after the first unlock (what widgets and the background need).
    public static func write(_ data: Data, to url: URL, untilFirstUnlock: Bool = false) throws {
        #if os(iOS)
        let protection: Data.WritingOptions =
            untilFirstUnlock ? .completeFileProtectionUntilFirstUserAuthentication : .completeFileProtection
        try data.write(to: url, options: [.atomic, protection])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }
}
