import Foundation

/// Where the vaults of the iPhone and iPad live (#1213): folders in the Documents folder of the app, which the person
/// also sees in the Files app.
///
/// The path of the app's container changes with updates and restores, so a vault in it is remembered by its path
/// relative to Documents instead of a bookmark.
public struct VaultContainer: Sendable {
    public var documents: URL

    public init(documents: URL) {
        self.documents = documents
    }

    public static var app: VaultContainer { VaultContainer(documents: .documentsDirectory) }

    /// What stands in front of the relative path in the "bookmark data" of a vault in Documents.
    private static let marker = "note62-documents:"

    /// The path of `folder` inside Documents; `nil` for Documents itself and for anything outside.
    public func relativePath(of folder: URL) -> String? {
        let base = Self.components(documents)
        let parts = Self.components(folder)
        guard parts.count > base.count, Array(parts.prefix(base.count)) == base else { return nil }
        return parts.dropFirst(base.count).joined(separator: "/")
    }

    /// The relative path kept in the bookmark data; `nil` for a bookmark of a folder elsewhere.
    public func relativePath(ofBookmark data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8), text.hasPrefix(Self.marker) else { return nil }
        let path = String(text.dropFirst(Self.marker.count))
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        return path
    }

    public func folder(atRelativePath path: String) -> URL {
        documents.appending(path: path, directoryHint: .isDirectory)
    }

    /// Whether the folder at this path is there now.
    public func hasFolder(atRelativePath path: String) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder(atRelativePath: path).path, isDirectory: &isFolder)
            && isFolder.boolValue
    }

    /// The folders in Documents, each of them a vault, by name. Hidden ones are left out (the Files app moves deleted
    /// folders into `.Trash`), and so are files.
    public func folders() -> [URL] {
        let found =
            (try? FileManager.default.contentsOfDirectory(
                at: documents, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return
            found
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// `outside` for folders elsewhere; a folder in Documents is remembered by its relative path.
    public func bookmarks(_ outside: BookmarkService = .live) -> BookmarkService {
        BookmarkService(
            make: { url in
                if let path = relativePath(of: url) { return Data((Self.marker + path).utf8) }
                return try outside.make(url)
            },
            resolve: { data in
                if let path = relativePath(ofBookmark: data) { return (folder(atRelativePath: path), false) }
                return try outside.resolve(data)
            })
    }

    /// With links resolved: the folder picker and the Files app may name the container through `/private`.
    private static func components(_ url: URL) -> [String] {
        url.standardizedFileURL.resolvingSymlinksInPath().pathComponents.filter { $0 != "/" }
    }
}

extension AppModel {
    /// Whether the remembered vault lies in Documents: it cannot be removed from the list, it would come back.
    public func isInContainer(_ recent: RecentVault) -> Bool {
        container?.relativePath(ofBookmark: recent.bookmark) != nil
    }

    /// The remembered vaults to offer: without those of Documents whose folder is not there any more (deleted or
    /// renamed in the Files app).
    public var listedRecents: [RecentVault] {
        recents.filter { !missingContainerVaults.contains($0.id) }
    }

    /// Looks into Documents again: what is gone, and what is there beside the remembered vaults (after a restore, or a
    /// folder the person put there).
    public func refreshContainer() {
        guard let container else { return }
        var missing: Set<UUID> = []
        var remembered: Set<String> = []
        for recent in recents {
            guard let path = container.relativePath(ofBookmark: recent.bookmark) else { continue }
            if container.hasFolder(atRelativePath: path) {
                remembered.insert(path)
            } else {
                missing.insert(recent.id)
            }
        }
        let others = container.folders().filter { folder in
            container.relativePath(of: folder).map { !remembered.contains($0) } ?? false
        }
        if missing != missingContainerVaults { missingContainerVaults = missing }
        if others != unlistedVaults { unlistedVaults = others }
    }
}
