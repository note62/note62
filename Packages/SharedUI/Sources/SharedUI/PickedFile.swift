import Foundation
import LockKit
import UniformTypeIdentifiers

/// A file picked in the Files app, pasted or dropped for a protected note (docs/16): it is read into memory, so no
/// readable working copy of it is ever written.
public enum PickedFile: Equatable, Sendable {
    case source(AttachmentSource)
    /// Over ``LockedAttachment/maximumPlainSize``; it was not read.
    case tooLarge
    case unreadable

    /// The file of a pasted or dropped item, in place where the system can give it so: a provider says no size, so
    /// its bytes are never asked for directly. A file the system made for the hand-over is deleted by it on return.
    @MainActor
    public static func inMemory(_ item: NSItemProvider, type: UTType, fallbackName: String) async -> PickedFile {
        // The system may name its hand-over file at random: the name is the one the item suggests.
        let name = item.suggestedName ?? fallbackName
        return await withCheckedContinuation { continuation in
            _ = item.loadInPlaceFileRepresentation(forTypeIdentifier: type.identifier) { url, _, _ in
                guard let url else { return continuation.resume(returning: .unreadable) }
                continuation.resume(returning: inMemory(url).named(name))
            }
        }
    }

    private func named(_ name: String) -> PickedFile {
        guard case .source(.named(let data, _, let fileExtension)) = self else { return self }
        let suggested = name as NSString
        let base = suggested.pathExtension.isEmpty ? name : suggested.deletingPathExtension
        return .source(.named(data, base: base, fileExtension: fileExtension))
    }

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
