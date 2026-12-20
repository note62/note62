import Foundation

/// Tells whether a folder is in the Trash. A security-scoped bookmark follows its folder when it is moved, so a vault
/// deleted in Finder still resolves, now to a place inside the Trash (#984). Replaceable in tests, which must never
/// touch the Trash of the user.
public struct TrashLocation: Sendable {
    /// The Trash folders to compare with (the Trash of the user; the Trash of another volume is found by its name).
    public var roots: @Sendable () -> [URL]

    public init(roots: @escaping @Sendable () -> [URL]) {
        self.roots = roots
    }

    /// The Trash of the user on this Mac.
    public static let live = TrashLocation(roots: {
        (try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: nil, create: false))
            .map { [$0] } ?? []
    })

    /// No Trash (tests that do not care).
    public static let none = TrashLocation(roots: { [] })

    /// Whether `url` is a Trash folder or lies inside one: the Trash of the user, or `.Trashes` on a volume.
    public func contains(_ url: URL) -> Bool {
        let path = Self.canonical(url)
        if path.split(separator: "/").contains(".Trashes") { return true }
        for root in roots() {
            let base = Self.canonical(root)
            if path == base || path.hasPrefix(base.hasSuffix("/") ? base : base + "/") { return true }
        }
        return false
    }

    /// The path with links resolved (`/var` and `/private/var`, a folder reached through a symbolic link).
    private static func canonical(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}
