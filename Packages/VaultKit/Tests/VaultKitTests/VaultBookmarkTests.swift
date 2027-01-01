#if os(macOS)
import Foundation
import Testing

@testable import VaultKit

@Suite struct VaultBookmarkTests {
    @Test func aBookmarkResolvesQuietlyAndAMissingFolderDoesNotComeBack() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bookmark-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bookmark = try VaultBookmark(folder: folder)
        let path = try bookmark.resolve().url.resolvingSymlinksInPath().path
        #expect(try bookmark.resolve(quietly: true).url.resolvingSymlinksInPath().path == path)

        try FileManager.default.removeItem(at: folder)
        _ = try? bookmark.resolve(quietly: true)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}
#endif
