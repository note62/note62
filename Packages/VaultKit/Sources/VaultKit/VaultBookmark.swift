#if os(macOS) || os(iOS)
import Foundation

/// Thin wrapper over security-scoped bookmarks: how the app remembers a vault folder the user picked.
///
/// macOS stores a security-scoped bookmark (works in the sandbox and outside it); on iOS the same call
/// creates a regular bookmark for a folder picked with `UIDocumentPickerViewController`.
public struct VaultBookmark: Sendable, Equatable {
    /// Opaque bookmark data; persist it (UserDefaults, a file in Application Support).
    public let data: Data

    public init(data: Data) {
        self.data = data
    }

    /// Creates a bookmark for a folder the user has just chosen.
    public init(folder: URL) throws {
        #if os(macOS)
        data = try folder.bookmarkData(
            options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        #else
        data = try folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
    }

    /// Resolves the bookmark. `isStale` means the folder moved or was renamed: create a new bookmark from
    /// the returned URL and store it.
    /// - Parameter quietly: never asks the user and connects no disk or server (macOS); a folder on one that is not
    ///   connected then does not resolve.
    public func resolve(quietly: Bool = false) throws -> (url: URL, isStale: Bool) {
        var stale = false
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions =
            quietly ? [.withSecurityScope, .withoutUI, .withoutMounting] : .withSecurityScope
        let url = try URL(
            resolvingBookmarkData: data, options: options, relativeTo: nil, bookmarkDataIsStale: &stale)
        #else
        let url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        #endif
        return (url, stale)
    }

    /// Resolves the bookmark, opens security-scoped access for the duration of `body` and passes it the
    /// opened ``Vault``. Access is always released afterwards.
    public func withVault<T>(ignore: IgnoreRules? = nil, _ body: (Vault) throws -> T) throws -> T {
        let (url, _) = try resolve()
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        return try body(try Vault.open(at: url, ignore: ignore))
    }
}
#endif
