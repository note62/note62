import Foundation
import LockKit

/// A file picked in the Files app, pasted or dropped for a protected note (docs/16): it is read into memory, so no
/// readable working copy of it is ever written.
public enum PickedFile: Equatable, Sendable {
    case source(AttachmentSource)
    /// Over ``LockedAttachment/maximumPlainSize``; it was not read.
    case tooLarge
    case unreadable

    /// Reads `url` with its security scope; a file that is in iCloud only is downloaded first.
    public static func inMemory(_ url: URL) -> PickedFile {
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }
        var result = PickedFile.unreadable
        var coordination: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, error: &coordination) { readable in
            guard let values = try? readable.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey]),
                values.isDirectory != true
            else { return }
            guard (values.fileSize ?? 0) <= LockedAttachment.maximumPlainSize else {
                result = .tooLarge
                return
            }
            guard let data = try? Data(contentsOf: readable) else { return }
            result = .source(
                .named(data, base: url.deletingPathExtension().lastPathComponent, fileExtension: url.pathExtension))
        }
        return result
    }
}
