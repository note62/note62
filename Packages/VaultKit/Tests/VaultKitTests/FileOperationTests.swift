import Foundation
import Testing

@testable import VaultKit

@Suite struct NoteTextTests {
    @Test func normalization() {
        #expect(NoteText.normalized("a\r\nb\rc") == "a\nb\nc\n")
        #expect(NoteText.normalized("a\n\n\n") == "a\n")
        #expect(NoteText.normalized("\u{FEFF}hello") == "hello\n")
        #expect(NoteText.normalized("") == "")
        #expect(NoteText.normalized("\n\n") == "")
        #expect(NoteText.normalized("a\n\nb") == "a\n\nb\n")
    }

    @Test func decodeDropsBOMAndRejectsInvalidUTF8() {
        #expect(NoteText.decode(Data([0xEF, 0xBB, 0xBF, 0x61])) == "a")
        #expect(NoteText.decode(Data([0x61, 0xFF])) == nil)
        #expect(NoteText.decode(Data()) == "")
    }
}

@Suite struct WriteTests {
    @Test func writesUTF8WithoutBOMAndWithSingleTrailingNewline() throws {
        try withVault { vault, folder in
            let written = try vault.writeNote("\u{FEFF}Ahoj\r\nsvět\r\n\r\n", to: "Poznámky/a.md")
            #expect(written == "Ahoj\nsvět\n")
            let bytes = try folder.read("Poznámky/a.md")
            #expect(Array(bytes) == Array("Ahoj\nsvět\n".utf8))
            #expect(bytes.first != 0xEF)
        }
    }

    @Test func replaceNoteKeepsTheTextExactlyAndNeedsAnExistingNote() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "x")
            try vault.replaceNote("\u{FEFF}Ahoj\r\nsvět\r\n\r\n", at: "a.md")
            #expect(Array(try folder.read("a.md")) == Array("\u{FEFF}Ahoj\r\nsvět\r\n\r\n".utf8))
            #expect(throws: VaultError.notFound("b.md")) { try vault.replaceNote("x", at: "b.md") }
            try folder.mkdir("dir")
            #expect(throws: VaultError.invalidPath("dir")) { try vault.replaceNote("x", at: "dir") }
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
            #expect(names.filter { $0.hasPrefix(TemporaryFile.prefix) }.isEmpty)
        }
    }

    @Test func aNoteWithALockedSiblingIsNeverCreatedAsAPlainFile() throws {
        try withVault { vault, folder in
            try folder.write("Secret.md.n62lock", "locked")
            #expect(throws: VaultError.alreadyExists("Secret.md")) { try vault.writeNote("plain", to: "Secret.md") }
            #expect(!FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("Secret.md").path))
            // A plain note that exists is still written (a note that is being locked is written until it is gone).
            try folder.write("Other.md", "x")
            try folder.write("Other.md.n62lock", "locked")
            try vault.writeNote("y", to: "Other.md")
            // The note had no final newline and the text has none: it stays that way (issue 252).
            #expect(try vault.readNote(at: "Other.md") == "y")
        }
    }

    @Test func overwritesAtomicallyAndLeavesNoTemporaryFiles() throws {
        try withVault { vault, folder in
            try vault.writeNote("one", to: "a.md")
            try vault.writeNote("two", to: "a.md")
            #expect(try vault.readNote(at: "a.md") == "two\n")
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
            #expect(names.filter { $0.hasPrefix(TemporaryFile.prefix) }.isEmpty)
        }
    }

    @Test func overwritePreservesPermissions() throws {
        try withVault { vault, folder in
            try vault.writeNote("one", to: "a.md")
            chmod(folder.path("a.md"), 0o600)
            try vault.writeNote("two", to: "a.md")
            let attributes = try FileManager.default.attributesOfItem(atPath: folder.path("a.md"))
            #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        }
    }

    @Test func rejectsPathsOutsideTheVaultAndProtectedAreas() throws {
        try withVault { vault, _ in
            let bad = [
                "", "/etc/passwd", "../x.md", "a/../../x.md", "a//b/../c.md", ".note62/vault.json", ".trash/a.md",
            ]
            for bad in bad {
                #expect(throws: VaultError.self, "path \(bad)") { try vault.writeNote("x", to: bad) }
            }
        }
    }

    @Test func refusesToWriteThroughSymbolicLinks() throws {
        let outside = try TempFolder("outside")
        defer { outside.cleanup() }
        try withVault { vault, folder in
            try folder.symlink("dir", to: outside.url.path)
            try outside.write("target.md", "keep\n")
            try folder.symlink("file.md", to: outside.path("target.md"))
            #expect(throws: VaultError.symbolicLink("dir/new.md")) { try vault.writeNote("x", to: "dir/new.md") }
            #expect(throws: VaultError.symbolicLink("file.md")) { try vault.writeNote("x", to: "file.md") }
            #expect(try String(bytes: outside.read("target.md"), encoding: .utf8) == "keep\n")
            #expect(!outside.exists("new.md"))
        }
    }

    @Test func readReportsMissingAndInvalidFiles() throws {
        try withVault { vault, folder in
            try folder.writeData("bad.md", Data([0xFF, 0xFE]))
            try folder.mkdir("dir")
            #expect(throws: VaultError.notFound("nope.md")) { try vault.readNote(at: "nope.md") }
            #expect(throws: VaultError.notUTF8("bad.md")) { try vault.readNote(at: "bad.md") }
            #expect(throws: VaultError.invalidPath("dir")) { try vault.readNote(at: "dir") }
        }
    }

    @Test func readKeepsContentAndDropsBOM() throws {
        try withVault { vault, folder in
            try folder.writeData("a.md", Data([0xEF, 0xBB, 0xBF] + Array("x\r\n".utf8)))
            #expect(try vault.readNote(at: "a.md") == "x\r\n")
        }
    }
}

@Suite struct MoveAndTrashTests {
    @Test func movesAndRenamesFilesAndFolders() throws {
        try withVault { vault, folder in
            try folder.write("a.md")
            try folder.write("dir/b.md")
            try vault.move(from: "a.md", to: "new/sub/a2.md")
            try vault.move(from: "dir", to: "dir2")
            #expect(folder.exists("new/sub/a2.md") && !folder.exists("a.md"))
            #expect(folder.exists("dir2/b.md") && !folder.exists("dir"))
        }
    }

    @Test func refusesToOverwriteOrMoveIntoItself() throws {
        try withVault { vault, folder in
            try folder.write("a.md")
            try folder.write("b.md")
            try folder.write("dir/x.md")
            #expect(throws: VaultError.alreadyExists("b.md")) { try vault.move(from: "a.md", to: "b.md") }
            #expect(throws: VaultError.invalidPath("dir/sub")) { try vault.move(from: "dir", to: "dir/sub") }
            #expect(throws: VaultError.notFound("zzz.md")) { try vault.move(from: "zzz.md", to: "q.md") }
            #expect(throws: VaultError.self) { try vault.move(from: "a.md", to: ".note62/a.md") }
        }
    }

    @Test func caseOnlyRenameWorks() throws {
        try withVault { vault, folder in
            try folder.write("note.md", "keep\n")
            try vault.move(from: "note.md", to: "Note.md")
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
            #expect(names.contains("Note.md") && !names.contains("note.md"))
            #expect(try vault.readNote(at: "Note.md") == "keep\n")
        }
    }

    @Test func trashKeepsRelativePathAndHidesFromTree() throws {
        try withVault { vault, folder in
            try folder.write("Notes/a.md", "hello\n")
            let trashed = try vault.moveToTrash("Notes/a.md")
            #expect(trashed == ".trash/Notes/a.md")
            #expect(!folder.exists("Notes/a.md"))
            #expect(String(bytes: try folder.read(".trash/Notes/a.md"), encoding: .utf8) == "hello\n")
            #expect(try vault.scan().files.isEmpty)
        }
    }

    @Test func trashCollisionsGetNumericSuffixes() throws {
        try withVault { vault, folder in
            var results: [String] = []
            for _ in 0..<3 {
                try folder.write("a.md")
                results.append(try vault.moveToTrash("a.md"))
            }
            #expect(results == [".trash/a.md", ".trash/a 2.md", ".trash/a 3.md"])
            try folder.write("dir/x.md")
            #expect(try vault.moveToTrash("dir") == ".trash/dir")
            try folder.write("dir/y.md")
            #expect(try vault.moveToTrash("dir") == ".trash/dir 2")
            #expect(folder.exists(".trash/dir 2/y.md"))
        }
    }

    @Test func trashRejectsMissingProtectedAndAlreadyTrashedItems() throws {
        try withVault { vault, _ in
            #expect(throws: VaultError.notFound("nope.md")) { try vault.moveToTrash("nope.md") }
            #expect(throws: VaultError.self) { try vault.moveToTrash(".note62") }
            #expect(throws: VaultError.self) { try vault.moveToTrash(".trash/a.md") }
            #expect(throws: VaultError.self) { try vault.moveToTrash("") }
        }
    }

    @Test func trashedSymbolicLinkIsRefused() throws {
        try withVault { vault, folder in
            try folder.symlink("link", to: "/tmp")
            #expect(throws: VaultError.symbolicLink("link")) { try vault.moveToTrash("link") }
        }
    }

    @Test func relativePathThroughASymbolicLinkToTheVaultRoot() throws {
        try withVault { vault, folder in
            let linkFolder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: linkFolder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: linkFolder) }
            let link = linkFolder.appendingPathComponent("v")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.url)
            #expect(vault.relativePath(of: link.appendingPathComponent("a/b.md")) == "a/b.md")
            #expect(vault.relativePath(of: linkFolder.appendingPathComponent("elsewhere.md")) == nil)
        }
    }

    @Test func relativePathOfURL() throws {
        try withVault { vault, folder in
            #expect(vault.relativePath(of: folder.url.appendingPathComponent("a/b.md")) == "a/b.md")
            #expect(vault.relativePath(of: folder.url) == "")
            #expect(vault.relativePath(of: folder.url.deletingLastPathComponent().appendingPathComponent("zz")) == nil)
        }
    }
}

@Suite struct CreateFileTests {
    @Test func createsFileWithFoldersAndExactBytes() throws {
        try withVault { vault, folder in
            let bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0xFF])
            try vault.createFile(bytes, at: "Notes/attachments/a.png")
            #expect(try folder.read("Notes/attachments/a.png") == bytes)
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path("Notes/attachments"))
            #expect(names == ["a.png"])
        }
    }

    @Test func neverReplacesAnExistingFile() throws {
        try withVault { vault, folder in
            try vault.createFile(Data([1]), at: "a.bin")
            #expect(throws: VaultError.alreadyExists("a.bin")) { try vault.createFile(Data([2]), at: "a.bin") }
            #expect(try folder.read("a.bin") == Data([1]))
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
            #expect(names.filter { $0.hasPrefix(TemporaryFile.prefix) }.isEmpty)
        }
    }

    @Test func refusesProtectedAndEscapingPaths() throws {
        try withVault { vault, _ in
            #expect(throws: VaultError.self) { try vault.createFile(Data(), at: ".note62/x") }
            #expect(throws: VaultError.self) { try vault.createFile(Data(), at: "../x") }
        }
    }

    @Test func refusesToGoThroughASymbolicLink() throws {
        try withVault { vault, folder in
            try folder.mkdir("real")
            try folder.symlink("link", to: folder.path("real"))
            #expect(throws: VaultError.symbolicLink("link/a.png")) { try vault.createFile(Data(), at: "link/a.png") }
            #expect(!folder.exists("real/a.png"))
        }
    }
}
