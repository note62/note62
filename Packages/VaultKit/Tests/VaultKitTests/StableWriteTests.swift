import Foundation
import Testing

@testable import VaultKit

/// A save that changes nothing leaves the file alone, so a Git repository around the vault sees no change and the
/// modification time and the inode stay (issue 592, part 1).
@Suite struct StableWriteTests {
    private struct Identity: Equatable {
        let inode: UInt64
        let modified: Date
    }

    private func identity(_ folder: TempFolder, _ relative: String) throws -> Identity {
        let attributes = try FileManager.default.attributesOfItem(atPath: folder.path(relative))
        return Identity(
            inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0,
            modified: attributes[.modificationDate] as? Date ?? .distantPast)
    }

    /// Writes the note with an old modification time, so a rewrite would show as a newer one.
    private func aged(_ folder: TempFolder, _ relative: String, _ data: Data) throws -> Identity {
        try folder.writeData(relative, data)
        let old = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: folder.path(relative))
        return try identity(folder, relative)
    }

    @Test func writingTheSameTextDoesNotRewriteTheNote() throws {
        try withVault { vault, folder in
            let before = try aged(folder, "a.md", Data("one\ntwo\n".utf8))
            try vault.writeNote("one\ntwo\n", to: "a.md")
            #expect(try identity(folder, "a.md") == before)
        }
    }

    @Test func aCRLFNoteWithABOMIsNotRewrittenByAnUnchangedSave() throws {
        try withVault { vault, folder in
            let bytes = Data("\u{FEFF}one\r\ntwo\r\n".utf8)
            let before = try aged(folder, "a.md", bytes)
            try vault.writeNote("one\ntwo\n", to: "a.md")
            #expect(try identity(folder, "a.md") == before)
            #expect(try folder.read("a.md") == bytes)
        }
    }

    @Test func aRealChangeStillWritesAndKeepsTheForm() throws {
        try withVault { vault, folder in
            let before = try aged(folder, "a.md", Data("one\r\ntwo\r\n".utf8))
            try vault.writeNote("one\ntwo\nthree\n", to: "a.md")
            #expect(try folder.read("a.md") == Data("one\r\ntwo\r\nthree\r\n".utf8))
            #expect(try identity(folder, "a.md") != before)
        }
    }

    @Test func aConditionalSaveOfTheSameTextDoesNotRewriteTheNote() throws {
        try withVault { vault, folder in
            let before = try aged(folder, "a.md", Data("\u{FEFF}one\r\ntwo\r\n".utf8))
            try vault.writeNote("one\ntwo\n", to: "a.md", ifUnchangedFrom: "one\ntwo\n")
            #expect(try identity(folder, "a.md") == before)
        }
    }

    @Test func aConditionalSaveStillRefusesAChangedFileWhenTheTextIsTheSame() throws {
        try withVault { vault, folder in
            _ = try aged(folder, "a.md", Data("other\n".utf8))
            #expect(throws: VaultError.self) {
                try vault.writeNote("one\n", to: "a.md", ifUnchangedFrom: "one\n")
            }
            #expect(try folder.read("a.md") == Data("other\n".utf8))
        }
    }

    @Test func replacingANoteWithTheSameBytesDoesNotRewriteIt() throws {
        try withVault { vault, folder in
            let before = try aged(folder, "a.md", Data("one\r\ntwo".utf8))
            try vault.replaceNote("one\r\ntwo", at: "a.md")
            #expect(try identity(folder, "a.md") == before)
        }
    }

    @Test func saveStaysBytewiseStableAcrossManySaves() throws {
        try withVault { vault, folder in
            try vault.writeNote("# Title\n\nBody\n", to: "n.md")
            let first = try folder.read("n.md")
            let before = try identity(folder, "n.md")
            for _ in 0..<5 { try vault.writeNote("# Title\n\nBody\n", to: "n.md") }
            #expect(try folder.read("n.md") == first)
            #expect(try identity(folder, "n.md") == before)
        }
    }

    @Test func theManifestIsNotRewrittenWhenTheRolesStay() throws {
        try withVault { vault, folder in
            try folder.mkdir("Areas")
            try vault.setFolderRole(.areas, to: "Areas")
            let path = ".note62/vault.json"
            let bytes = try folder.read(path)
            let old = Date(timeIntervalSince1970: 1_000_000_000)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: folder.path(path))
            try vault.setFolderRole(.areas, to: "Areas")
            #expect(try folder.read(path) == bytes)
            #expect(try identity(folder, path).modified == old)
        }
    }

    @Test func theTemporaryNameOfAWriteIsIgnoredByEveryRule() {
        #expect(IgnoreRules.default.isIgnored(".n62tmp-6C1B2E1A", isDirectory: false))
        #expect(IgnoreRules.default.isIgnoredWithAncestors("A/B/.n62tmp-x", isDirectory: false))
        #expect(GitIgnoreRecommendation.lines.contains(".n62tmp-*"))
    }
}
