import Foundation
import Testing

@testable import VaultKit

/// `createFile(movingFrom:at:)`: a file received outside the vault is moved into it and never replaces anything.
struct MovedFileTests {
    private func staged(_ text: String, in folder: TempFolder) throws -> URL {
        let url = folder.url.appendingPathComponent("staged-\(UUID().uuidString)")
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test(arguments: [false, true])
    func theFileMovesIntoTheVaultAndCreatesFolders(acrossVolumes: Bool) throws {
        try withVault { vault, folder in
            let outside = try TempFolder("staging")
            defer { outside.cleanup() }
            let source = try staged("content", in: outside)
            try vault.createFile(movingFrom: source, at: "Notes/attachments/a.bin", byCopy: acrossVolumes)
            #expect(try folder.read("Notes/attachments/a.bin") == Data("content".utf8))
            #expect(!FileManager.default.fileExists(atPath: source.path))
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path("Notes/attachments"))
            #expect(names == ["a.bin"])
        }
    }

    @Test(arguments: [false, true])
    func aTakenNameIsNeverReplaced(acrossVolumes: Bool) throws {
        try withVault { vault, folder in
            let outside = try TempFolder("staging")
            defer { outside.cleanup() }
            try vault.createFile(Data("old".utf8), at: "a.bin")
            let source = try staged("new", in: outside)
            #expect(throws: VaultError.alreadyExists("a.bin")) {
                try vault.createFile(movingFrom: source, at: "a.bin", byCopy: acrossVolumes)
            }
            #expect(try folder.read("a.bin") == Data("old".utf8))
            // The source stays, so the caller may try another name.
            #expect(FileManager.default.fileExists(atPath: source.path))
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
            #expect(names.filter { $0.hasPrefix(TemporaryFile.prefix) }.isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func aLinkedFolderOnTheWayIsRefused(acrossVolumes: Bool) throws {
        try withVault { vault, folder in
            let outside = try TempFolder("outside")
            defer { outside.cleanup() }
            try folder.symlink("linked", to: outside.url.path)
            let source = try staged("x", in: outside)
            #expect(throws: VaultError.symbolicLink("linked/a.bin")) {
                try vault.createFile(movingFrom: source, at: "linked/a.bin", byCopy: acrossVolumes)
            }
            #expect(!FileManager.default.fileExists(atPath: outside.path("a.bin")))
        }
    }

    @Test func aLinkAsTheSourceIsNotFollowed() throws {
        try withVault { vault, folder in
            let outside = try TempFolder("outside")
            defer { outside.cleanup() }
            let target = try staged("secret", in: outside)
            let link = outside.url.appendingPathComponent("link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            #expect(throws: (any Error).self) { try vault.createFile(movingFrom: link, at: "a.bin") }
            #expect(!FileManager.default.fileExists(atPath: folder.path("a.bin")))
        }
    }
}
