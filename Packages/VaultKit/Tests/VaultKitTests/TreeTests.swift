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

    @Test func scanLeavesOutIgnoredItemsAtAnyDepthAndOnlyTheTopLevelMetadataFolder() throws {
        try withVault(ignore: IgnoreRules(patterns: ["Drafts/old", "*.bak", "Skryt\u{FD}/"])) { vault, folder in
            try folder.write("a.md")
            try folder.write("Drafts/old/x.md")
            try folder.write("Drafts/new.md")
            try folder.write("deep/er/.GIT/config")
            try folder.write("deep/er/n.bak")
            try folder.write("deep/er/.DS_STORE")
            try folder.write("Skryt\u{FD}/s.md")
            // Only the root-level `.note62` is the vault's metadata; a nested folder of that name is content.
            try folder.write("deep/.note62/n.md")
            let tree = try vault.scan()
            #expect(tree.files.map(\.path).sorted() == ["Drafts/new.md", "a.md", "deep/.note62/n.md"])
            #expect(tree.issues.isEmpty)
        }
    }

    @Test func scanReportsSizeAndModificationDateOfFilesAndFolders() throws {
        try withVault { vault, folder in
            try folder.write("sub/a.md", "12345")
            let tree = try vault.scan()
            let sub = try #require(tree.root?.children.first)
            let note = try #require(sub.children.first)
            #expect(note.size == 5)
            let attributes = try FileManager.default.attributesOfItem(
                atPath: folder.url.appendingPathComponent("sub/a.md").path)
            #expect(note.modified == attributes[.modificationDate] as? Date)
            #expect(sub.modified != nil)
        }
    }

    @Test func foldedAndNormalizedKeepAsciiFastPathEquivalentToTheFullMapping() {
        for name in [
            ".DS_Store", "README.md", "A b/C", "", ".NOTE62", "x\u{200C}y", "Cafe\u{301}", "\u{17F}", "Stra\u{DF}e",
        ] {
            let ascii = name.utf8.allSatisfy { $0 < 0x80 }
            guard ascii else { continue }
            #expect(VaultPath.normalized(name) == name.precomposedStringWithCanonicalMapping)
            #expect(VaultPath.folded(name) == name.lowercased().folding(options: .caseInsensitive, locale: nil))
        }
        #expect(VaultPath.folded("x\u{200C}y") == "xy")
        #expect(VaultPath.folded("\u{17F}") == "s")
    }

    @Test func scanModificationDatesEqualFoundationsForAnyTime() throws {
        // (seconds, nanoseconds) with nanoseconds in 0..<1e9, as `utimensat` wants them; set without Foundation's
        // `setAttributes`, which refuses negative fractional times on Linux.
        let times: [(sec: Int, nsec: Int)] = [
            (-86_401, 876_543_211), (-2, 500_000_000), (0, 1_000), (1, 250_000_000), (500_000_000, 987_654_000),
            (978_307_199, 999_999_000), (978_307_200, 1_000), (1_700_000_000, 123_456_000),
            (1_700_000_000, 500_000_000),
        ]
        try withVault { vault, folder in
            for (index, time) in times.enumerated() {
                try folder.write("n\(index).md")
                let path = folder.url.appendingPathComponent("n\(index).md").path
                var stamps = [
                    timespec(tv_sec: time.sec, tv_nsec: time.nsec), timespec(tv_sec: time.sec, tv_nsec: time.nsec),
                ]
                let result = utimensat(AT_FDCWD, path, &stamps, 0)
                #expect(result == 0, "utimensat \(path)")
            }
            let tree = try vault.scan()
            #expect(tree.notes.count == times.count)
            for note in tree.notes {
                let path = folder.url.appendingPathComponent(note.path).path
                let attributes = try FileManager.default.attributesOfItem(atPath: path)
                #expect(note.modified == attributes[.modificationDate] as? Date, "\(note.path)")
            }
        }
    }

    @Test func fileIdentityDoesNotTrapOnNegativeDeviceNumbers() {
        let negative = FileIdentity(device: Int32(-1), inode: UInt64(5))
        #expect(negative.device == UInt64.max)
        #expect(negative == FileIdentity(device: Int64(-1), inode: Int64(5)))
        #expect(negative != FileIdentity(device: Int32(1), inode: UInt64(5)))
    }
}
