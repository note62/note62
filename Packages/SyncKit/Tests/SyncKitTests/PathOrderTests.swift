import Foundation
import Testing

@testable import SyncKit

@Suite struct PathOrderTests {
    /// The ordering as it was before the folders were looked up in advance: every remote file searched the whole array.
    private func reference(_ sorted: [String], isRemoteFile: (String) -> Bool) -> [String] {
        var ordered = sorted
        for parent in sorted where isRemoteFile(parent) {
            let prefix = parent + "/"
            guard let at = ordered.firstIndex(of: parent) else { continue }
            guard let last = ordered.lastIndex(where: { $0.hasPrefix(prefix) }), last > at else { continue }
            ordered.remove(at: at)
            ordered.insert(parent, at: last)
        }
        return ordered
    }

    @Test func theOrderIsTheSameAsBeforeForPathsWithSwappedFoldersAndFiles() throws {
        let paths = [
            "a", "a-b.md", "a/b", "a/b/c.md", "a/d.md", "b.md", "c", "c/x/y.md", "c/z.md", "d", "e/f", "e/f.md",
            "z/a", "z/a/b/c", "z/a/b",
        ].sorted()
        let files: Set<String> = ["a", "a/b", "c", "d", "e/f", "b.md", "z/a", "z/a/b", "a-b.md"]
        let expected = reference(paths) { files.contains($0) }
        let actual = SyncEngine.placingFilesAfterTheirContents(paths) { files.contains($0) }
        #expect(actual == expected)
        // The files that were folders come behind everything below them.
        let folderA = try #require(actual.firstIndex(of: "a"))
        let folderC = try #require(actual.firstIndex(of: "c"))
        let fileInA = try #require(actual.firstIndex(of: "a/d.md"))
        let fileInC = try #require(actual.firstIndex(of: "c/z.md"))
        #expect(folderA > fileInA)
        #expect(folderC > fileInC)
    }

    @Test func aReadableFileComesAfterItsTwinOnlyWhenTheTwinIsGoneFromTheServer() {
        let paths = ["Kept.md", "Kept.md.n62lock", "Secret.md", "Secret.md.n62lock", "pic.png", "pic.png.n62lock"]
        let gone: Set<String> = ["Secret.md.n62lock", "pic.png.n62lock", "Kept.md"]
        let actual = SyncEngine.placingReleasedFilesAfterTheirTwins(paths) { gone.contains($0) }
        #expect(
            actual == ["Kept.md", "Kept.md.n62lock", "Secret.md.n62lock", "Secret.md", "pic.png.n62lock", "pic.png"])
        #expect(SyncEngine.placingReleasedFilesAfterTheirTwins(paths) { _ in false } == paths)
    }

    @Test func manyPathsWithoutSwapsAreOrderedInLinearTime() {
        let paths = (0..<20_000).map { "folder\($0 % 200)/sub\($0 % 37)/note\($0).md" }.sorted()
        let start = Date()
        let actual = SyncEngine.placingFilesAfterTheirContents(paths) { _ in true }
        // Every one of them is a file on the server, none has anything below it: the order does not change. The
        // quadratic search needed several seconds for this; the limit is generous, so a loaded machine passes too.
        #expect(actual == paths)
        #expect(Date().timeIntervalSince(start) < 2)
    }
}
