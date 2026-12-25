/// How the settings "Bold Folders" and "Dimmed Folders" style the rows of the tree, on the Mac and on iPhone and
/// iPad alike (docs/14).
public struct TreeFolderStyle: Equatable, Sendable {
    private let boldFolders: Bool
    private let dimFolders: Set<String>

    public init(settings: AppearanceSettings) {
        boldFolders = settings.boldFolders
        dimFolders = Set(settings.dimFolders)
    }

    /// Only the names of folders are bold.
    public func isBold(isFolder: Bool) -> Bool { boldFolders && isFolder }

    /// A row is dimmed when its path, or the path of a folder above it, is in the list of the setting.
    public func isDimmed(_ path: String) -> Bool {
        dimFolders.contains { $0 == path || path.hasPrefix($0 + "/") }
    }
}
