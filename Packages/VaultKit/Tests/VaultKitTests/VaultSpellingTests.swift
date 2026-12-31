import Foundation
import Testing

@testable import VaultKit

#if canImport(Glibc)
import Glibc
#endif

/// `Vault.existingSpelling(of:)`: a path in the other Unicode form leads to the item that is on the disk.
@Suite struct VaultSpellingTests {
    private static let composed = "Caf\u{E9}"
    private static let decomposed = "Cafe\u{301}"

    /// Makes folders and empty files with exactly these names (POSIX calls: Foundation changes them on macOS).
    private func withVault(folders: [String], files: [String], _ body: (Vault, URL) throws -> Void) throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        let root = folder.url
        for name in folders { try #require(mkdir(root.path + "/" + name, 0o755) == 0) }
        for file in files { fclose(try #require(fopen(root.path + "/" + file, "w"))) }
        try body(try Vault.open(at: root), root)
    }

    private func same(_ a: String, _ b: String) -> Bool { a.unicodeScalars.elementsEqual(b.unicodeScalars) }

    @Test func theFormOfTheDiskIsFoundInBothDirections() throws {
        for (disk, typed) in [(Self.composed, Self.decomposed), (Self.decomposed, Self.composed)] {
            try withVault(folders: [disk], files: ["\(disk)/\(disk).md"]) { vault, _ in
                #expect(same(vault.existingSpelling(of: "\(typed)/\(typed).md"), "\(disk)/\(disk).md"))
                #expect(same(vault.existingSpelling(of: "\(disk)/\(disk).md"), "\(disk)/\(disk).md"))
                #expect(same(vault.existingSpelling(of: typed), disk))
            }
        }
    }

    @Test func whatIsNotThereStaysAsGiven() throws {
        try withVault(folders: [Self.decomposed], files: []) { vault, _ in
            let new = "\(Self.composed)/\(Self.composed)/x.md"
            #expect(same(vault.existingSpelling(of: new), "\(Self.decomposed)/\(Self.composed)/x.md"))
            // Another letter case is another name here, and a path never leaves the vault.
            #expect(same(vault.existingSpelling(of: "CAF\u{C9}"), "CAF\u{C9}"))
            #expect(same(vault.existingSpelling(of: "../\(Self.composed)"), "../\(Self.composed)"))
            #expect(vault.existingSpelling(of: "") == "")
            #expect(vault.existingSpelling(of: "a/b.md") == "a/b.md")
        }
    }

    @Test func aLinkIsNotFollowed() throws {
        try withVault(folders: ["Inner"], files: ["Inner/\(Self.decomposed).md"]) { vault, root in
            try #require(symlink("Inner", root.path + "/Link") == 0)
            let path = "Link/\(Self.composed).md"
            #expect(same(vault.existingSpelling(of: path), path))
        }
    }

    #if os(Linux)
    /// An ASCII letter can have another form too: the Kelvin sign is a form of `K`.
    @Test func anASCIINameFindsItsOtherForm() throws {
        try withVault(folders: ["\u{212A}"], files: ["\u{212A}/a.md"]) { vault, _ in
            #expect(same(vault.existingSpelling(of: "K/a.md"), "\u{212A}/a.md"))
            #expect(same(vault.existingSpelling(of: "K/New.md"), "\u{212A}/New.md"))
        }
    }

    /// Both forms side by side (made before by something else): each path keeps leading to its own item.
    @Test func theExactFormWinsWhenBothAreThere() throws {
        try withVault(folders: [], files: ["\(Self.composed).md", "\(Self.decomposed).md"]) { vault, _ in
            for name in [Self.composed, Self.decomposed] {
                #expect(same(vault.existingSpelling(of: name + ".md"), name + ".md"))
            }
        }
    }
    #endif
}
