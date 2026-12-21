import Foundation
import Testing

@testable import SharedUI

@MainActor
@Suite struct VaultLocationTests {
    private let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)

    @Test func abbreviatesHomeFolder() {
        let folder = URL(fileURLWithPath: "/Users/someone/Documents/Notes", isDirectory: true)
        #expect(VaultLocation.displayPath(of: folder, home: home) == "~/Documents/Notes")
        #expect(VaultLocation.displayPath(of: home, home: home) == "~")
    }

    @Test func defaultHomeIsTheCurrentUsersHome() {
        let folder = URL(fileURLWithPath: NSHomeDirectory() + "/Notes", isDirectory: true)
        #expect(VaultLocation.displayPath(of: folder) == "~/Notes")
    }

    @Test func keepsPathsOutsideHome() {
        let folder = URL(fileURLWithPath: "/Volumes/Disk/Notes", isDirectory: true)
        #expect(VaultLocation.displayPath(of: folder, home: home) == "/Volumes/Disk/Notes")
        // A sibling whose name only starts like the home folder is not inside it.
        let sibling = URL(fileURLWithPath: "/Users/someone-else/Notes", isDirectory: true)
        #expect(VaultLocation.displayPath(of: sibling, home: home) == "/Users/someone-else/Notes")
    }

    @Test func existingFolderIsReturned() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("vault-location-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(VaultLocation.existingFolder(folder) == folder)
    }

    @Test func missingFolderIsNotCreated() {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("vault-location-missing-\(UUID().uuidString)", isDirectory: true)
        #expect(VaultLocation.existingFolder(folder) == nil)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func fileIsNotAFolder() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("vault-location-\(UUID().uuidString).txt")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(VaultLocation.existingFolder(file) == nil)
    }

    @Test func modelReportsMissingFolderOfRemembered() throws {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("vault-location-gone-\(UUID().uuidString)", isDirectory: true)
        let bookmarks = FakeBookmarks()
        let recent = RecentVault(
            id: UUID(), name: "Gone", bookmark: try bookmarks.service.make(missing), lastOpened: Date())
        let model = AppModel(
            store: InMemoryVaultStore(), bookmarks: bookmarks.service,
            welcomeNote: { WelcomeNote(fileName: "Welcome.md", text: "") }, watcherBackend: .polling(interval: 0.1))
        #expect(model.existingFolder(of: recent) == nil)
        #expect(model.displayPath(of: recent) == VaultLocation.displayPath(of: missing))
        #expect(!FileManager.default.fileExists(atPath: missing.path))
        bookmarks.broken = true
        #expect(model.displayPath(of: recent) == nil)
    }
}
