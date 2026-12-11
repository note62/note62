import Foundation
import Testing

@testable import VaultKit

@Suite struct TreeTests {
    @Test func listsFilesAndFoldersSorted() throws {
        try withVault { vault, folder in
            try folder.write("b.md")
            try folder.write("a.md")
            try folder.write("Projekty/z.md")
            try folder.write("Projekty/img/logo.png", "png")
            try folder.mkdir("Prázdná")
            let tree = try vault.scan()
            let root = try #require(tree.root)
            #expect(root.children.map(\.name) == ["Projekty", "Prázdná", "a.md", "b.md"])
            let projekty = try #require(root.children.first)
            #expect(projekty.children.map(\.name) == ["img", "z.md"])
            #expect(tree.files.map(\.path).sorted() == ["Projekty/img/logo.png", "Projekty/z.md", "a.md", "b.md"])
            #expect(tree.notes.map(\.path).sorted() == ["Projekty/z.md", "a.md", "b.md"])
            #expect(tree.issues.isEmpty)
        }
    }

    @Test func reportsSizeAndModificationDate() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "12345")
            let note = try #require(try vault.scan().notes.first)
            #expect(note.size == 5)
            #expect(note.modified != nil)
        }
    }

    @Test func ignoresMetadataAndIgnoredItems() throws {
        try withVault(ignore: IgnoreRules(patterns: ["*.bak"])) { vault, folder in
            try folder.write("a.md")
            try folder.write(".git/config")
            try folder.write(".DS_Store")
            try folder.write(".trash/old.md")
            try folder.write("x/.DS_Store")
            try folder.write("x/n.bak")
            try folder.write(".n62tmp-abc")
            let tree = try vault.scan()
            #expect(tree.files.map(\.path) == ["a.md"])
            // .note62/vault.json exists but is not content.
            #expect(folder.exists(".note62/vault.json"))
        }
    }

    @Test func symbolicLinksAreSkippedAndReported() throws {
        let outside = try TempFolder("outside")
        defer { outside.cleanup() }
        try outside.write("secret.md")
        try withVault { vault, folder in
            try folder.write("a.md")
            try folder.symlink("loop", to: ".")
            try folder.symlink("linked", to: outside.url.path)
            try folder.symlink("note.md", to: outside.path("secret.md"))
            let tree = try vault.scan()
            #expect(tree.files.map(\.path) == ["a.md"])
            let linked = tree.issues.filter { $0.kind == .symbolicLink }.map(\.path).sorted()
            #expect(linked == ["linked", "loop", "note.md"])
        }
    }

    @Test func nonUTF8NoteIsReportedWithoutFailingTheWalk() throws {
        try withVault { vault, folder in
            try folder.write("good.md", "ok\n")
            try folder.writeData("bad.md", Data([0x66, 0xFF, 0xFE, 0x0A]))
            let plain = try vault.scan()
            #expect(plain.notes.count == 2)
            #expect(plain.issues.isEmpty)
            let verified = try vault.scan(verifyNotes: true)
            #expect(verified.notes.count == 2)
            #expect(verified.issues.map(\.kind) == [.notUTF8])
            #expect(verified.issues.first?.path == "bad.md")
        }
    }

    @Test(.enabled(if: getuid() != 0, "root ignores file permissions"))
    func unreadableFolderIsReportedWithoutFailingTheWalk() throws {
        try withVault { vault, folder in
            try folder.write("a.md")
            try folder.write("locked/b.md")
            try folder.write("locked-file.md")
            chmod(folder.path("locked"), 0o000)
            chmod(folder.path("locked-file.md"), 0o000)
            defer {
                chmod(folder.path("locked"), 0o755)
                chmod(folder.path("locked-file.md"), 0o644)
            }
            let tree = try vault.scan(verifyNotes: true)
            #expect(tree.notes.map(\.path).contains("a.md"))
            #expect(tree.issues.filter { $0.kind == .unreadable }.map(\.path).sorted() == ["locked", "locked-file.md"])
        }
    }

    @Test func subtreeScan() throws {
        try withVault { vault, folder in
            try folder.write("a.md")
            try folder.write("sub/b.md")
            try folder.write("sub/deep/c.md")
            let tree = try vault.scan(subtree: "sub")
            #expect(tree.root?.path == "sub")
            #expect(tree.files.map(\.path).sorted() == ["sub/b.md", "sub/deep/c.md"])
            #expect(try vault.scan(subtree: "missing").root == nil)
            #expect(try vault.scan(subtree: ".git").root == nil)
        }
    }

    @Test func subtreeThatIsASymbolicLinkIsNotScanned() throws {
        let outside = try TempFolder("outside")
        defer { outside.cleanup() }
        try outside.write("x.md")
        try withVault { vault, folder in
            try folder.symlink("link", to: outside.url.path)
            let tree = try vault.scan(subtree: "link")
            #expect(tree.root == nil)
            #expect(tree.issues.map(\.kind) == [.symbolicLink])
        }
    }

    @Test func unicodeNamesAreKeptAsTheFileSystemSpellsThem() throws {
        try withVault { vault, folder in
            try folder.write("Úkoly/\u{161}ablona.md")
            let note = try #require(try vault.scan().notes.first)
            #expect(note.path == "Úkoly/\u{161}ablona.md")
            #expect(try vault.readNote(at: note.path) == "x\n")
        }
    }
}
