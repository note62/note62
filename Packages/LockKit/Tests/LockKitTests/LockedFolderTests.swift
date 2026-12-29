import Foundation
import Testing

@_spi(Testing) @testable import LockKit

@Suite struct LockedFolderTests {
    @Test func marksSurviveAndAreRemovedWithTheirSubfolders() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = LockedFolderStorage(vaultRoot: root)
        #expect(storage.paths().isEmpty)

        try storage.mark("Private")
        try storage.mark("Private/")  // the same folder: the same file
        try storage.mark("Work/Deep")
        #expect(Set(storage.paths()) == ["Private", "Work/Deep"])
        let names = try FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent(".note62/locked-folders").path)
        #expect(names.count == 2)

        try storage.mark("Private/Inner")
        try storage.unmark("Private")
        #expect(storage.paths() == ["Work/Deep"])
        #expect(throws: LockError.self) { try storage.mark("") }

        try storage.mark("Work/\u{301}Inner")
        try storage.unmark("Work")
        #expect(storage.paths().isEmpty, "all marks below Work are gone")
    }

    @Test func aCopyOfAMarkGoesWithIt() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = LockedFolderStorage(vaultRoot: root)
        try storage.mark("Private")
        try storage.mark("Work")
        let folder = root.appendingPathComponent(".note62/locked-folders")
        try Data(#"{"version":1,"path":"Private"}"#.utf8).write(to: folder.appendingPathComponent("copy 2.json"))
        try storage.unmark("Private")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
        #expect(storage.paths() == ["Work"])
    }

    @Test func aDamagedFileIsSkipped() throws {
        let root = try Fixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = LockedFolderStorage(vaultRoot: root)
        try storage.mark("Private")
        let folder = root.appendingPathComponent(".note62/locked-folders")
        try Data("not json".utf8).write(to: folder.appendingPathComponent("broken.json"))
        try Data(#"{"version":1,"path":"Other"}"#.utf8).write(to: folder.appendingPathComponent("wrongname.json"))
        #expect(storage.paths() == ["Private"])
    }

    @Test func aFolderBelowAMarkedOneIsLocked() {
        let marked = ["Private", "Work/Deep"]
        #expect(LockedFolderStorage.isLocked(folder: "Private", among: marked))
        #expect(LockedFolderStorage.isLocked(folder: "Private/Sub/Sub", among: marked))
        #expect(!LockedFolderStorage.isLocked(folder: "PrivateTwo", among: marked))
        #expect(!LockedFolderStorage.isLocked(folder: "Work", among: marked))
        #expect(!LockedFolderStorage.isLocked(folder: "", among: marked))
        // A name that starts with a combining accent is still below its parent.
        #expect(LockedFolderStorage.isLocked(folder: "Private/\u{301}Sub", among: marked))
        // The same folder on a case-insensitive volume.
        #expect(LockedFolderStorage.isLocked(folder: "private/Sub", among: marked))
        #expect(LockedFolderStorage.isLocked(folder: "WORK/deep", among: marked))
    }
}
