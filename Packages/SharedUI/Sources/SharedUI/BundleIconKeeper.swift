#if os(macOS)
import AppKit

/// Puts the chosen icon on the app bundle itself (#1238): Stage Manager and Finder show the icon of the bundle, which
/// neither `applicationIconImage` nor the Dock tile plug-in changes. The writer is `NSWorkspace.setIcon`, which adds
/// the file `Icon\r` and the Finder information of the bundle folder; the signed contents stay, but
/// `codesign --verify --strict` rejects the app while the icon is set (docs/09).
@MainActor
public struct BundleIconKeeper {
    /// The preference with the name of the image this app put on its bundle.
    public static let appliedKey = "BundleIconApplied"

    private let bundlePath: String
    private let defaults: UserDefaults
    private let image: (String) -> NSImage?
    private let setIcon: (NSImage?, String) -> Bool

    public init(
        bundlePath: String, defaults: UserDefaults = .standard, image: @escaping (String) -> NSImage?,
        setIcon: @escaping (NSImage?, String) -> Bool = { NSWorkspace.shared.setIcon($0, forFile: $1) }
    ) {
        self.bundlePath = bundlePath
        self.defaults = defaults
        self.image = image
        self.setIcon = setIcon
    }

    /// Shows the image set `imageName` on the bundle, or with `nil` (the default style) removes the icon the app put
    /// there; an icon it did not put there stays. Writes only a change, or an icon that an update took away. A bundle
    /// that cannot be written stays as it is, and the next call tries again.
    public func apply(_ imageName: String?) {
        let applied = defaults.string(forKey: Self.appliedKey)
        let hasIcon = FileManager.default.fileExists(atPath: bundlePath + "/Icon\r")
        if let imageName {
            guard imageName != applied || !hasIcon, let image = image(imageName), setIcon(image, bundlePath) else {
                return
            }
            defaults.set(imageName, forKey: Self.appliedKey)
        } else if applied != nil {
            guard !hasIcon || setIcon(nil, bundlePath) else { return }
            defaults.removeObject(forKey: Self.appliedKey)
        }
    }
}
#endif
