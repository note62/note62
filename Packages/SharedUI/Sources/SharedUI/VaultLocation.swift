import Foundation

/// Where a vault lives on disk: the path text shown to the user and the check that the folder still exists.
public enum VaultLocation {
    /// The full folder path with the home folder abbreviated to `~` (`/Users/me/Notes` becomes `~/Notes`).
    public static func displayPath(
        of folder: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String {
        let path = folder.standardizedFileURL.path
        let homePath = home.standardizedFileURL.path
        if path == homePath { return "~" }
        let prefix = homePath.hasSuffix("/") ? homePath : homePath + "/"
        guard path.hasPrefix(prefix) else { return path }
        return "~/" + path.dropFirst(prefix.count)
    }

    /// `folder` when it exists and is a directory, otherwise `nil`. Nothing is created.
    public static func existingFolder(_ folder: URL) -> URL? {
        let scope = SecurityScope(url: folder)
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory)
        withExtendedLifetime(scope) {}
        return exists && isDirectory.boolValue ? folder : nil
    }
}
