/// How the settings "Bold Folders", "Dimmed Folders" and "Dim the Archive" style the rows of the tree, on the Mac and on iPhone and
/// iPad alike (docs/14).
public struct TreeFolderStyle: Equatable, Sendable {
    private let boldFolders: Bool
    private let dimFolders: Set<String>

    /// - Parameter archiveFolder: The folder with the role Archive (``VaultSession/folderStyle(_:)``).
    init(settings: AppearanceSettings, archiveFolder: String?) {
        boldFolders = settings.boldFolders
        var dimmed = Set(settings.dimFolders)
        if settings.dimsArchive, let archiveFolder { dimmed.insert(archiveFolder) }
        dimFolders = dimmed
    }

    /// Only the names of folders are bold.
    public func isBold(isFolder: Bool) -> Bool { boldFolders && isFolder }

    /// A row is dimmed when its path, or the path of a folder above it, is in the list of the setting or is
    /// the archive.
    public func isDimmed(_ path: String) -> Bool {
        dimFolders.contains { $0 == path || path.hasPrefix($0 + "/") }
    }
}
