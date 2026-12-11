import Foundation
import Testing

@testable import VaultKit

@Suite struct VaultOpenTests {
    @Test func createsManifestWhenMissing() throws {
        try withVault { vault, folder in
            #expect(folder.exists(".note62/vault.json"))
            #expect(vault.manifest.formatVersion == VaultManifest.currentFormatVersion)
            #expect(vault.name == folder.url.lastPathComponent)
            let text = try #require(String(bytes: folder.read(".note62/vault.json"), encoding: .utf8))
            #expect(text.contains("\"vaultID\""))
            #expect(text.hasSuffix("\n"))
        }
    }

    @Test func reopeningKeepsVaultID() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        let first = try Vault.open(at: folder.url)
        let second = try Vault.open(at: folder.url)
        #expect(first.id == second.id)
    }

    @Test func existingManifestIsRespected() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        let id = UUID()
        try folder.write(
            ".note62/vault.json", "{\"vaultID\":\"\(id.uuidString)\",\"formatVersion\":1,\"name\":\"Moje\"}")
        let vault = try Vault.open(at: folder.url)
        #expect(vault.id == id)
        #expect(vault.name == "Moje")
    }

    @Test func newerFormatVersionIsRefused() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        try folder.write(
            ".note62/vault.json", "{\"vaultID\":\"\(UUID().uuidString)\",\"formatVersion\":99,\"name\":\"X\"}")
        #expect(throws: VaultError.unsupportedFormatVersion(99)) { try Vault.open(at: folder.url) }
    }

    @Test func malformedManifestIsRefused() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        try folder.write(".note62/vault.json", "not json")
        #expect(throws: VaultError.self) { try Vault.open(at: folder.url) }
    }

    @Test func missingFolderIsRefused() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        #expect(throws: VaultError.self) { try Vault.open(at: folder.url.appendingPathComponent("nope")) }
    }

    @Test func ignorePatternsComeFromSettings() throws {
        let folder = try TempFolder()
        defer { folder.cleanup() }
        try folder.write(".note62/settings.json", "{\"ignore\":[\"*.tmp\",\"Drafts/\"]}")
        try folder.write("a.md")
        try folder.write("b.tmp")
        try folder.write("Drafts/c.md")
        let vault = try Vault.open(at: folder.url)
        #expect(try vault.scan().files.map(\.path) == ["a.md"])
    }
}

@Suite struct IgnoreRulesTests {
    @Test func builtInPatterns() {
        let rules = IgnoreRules.default
        #expect(rules.isIgnored(".git", isDirectory: true))
        #expect(rules.isIgnored("Notes/.DS_Store", isDirectory: false))
        #expect(rules.isIgnored(".trash", isDirectory: true))
        #expect(rules.isIgnored("Notes/.n62tmp-1234", isDirectory: false))
        #expect(!rules.isIgnored("Notes/a.md", isDirectory: false))
    }

    @Test func nameAndPathPatterns() {
        let rules = IgnoreRules(patterns: ["*.tmp", "Drafts/old", "build/", "# comment", ""])
        #expect(rules.isIgnored("x/y.tmp", isDirectory: false))
        #expect(rules.isIgnored("Drafts/old", isDirectory: false))
        #expect(!rules.isIgnored("Other/Drafts/old", isDirectory: false))
        #expect(rules.isIgnored("a/build", isDirectory: true))
        #expect(!rules.isIgnored("a/build", isDirectory: false))
        #expect(!rules.isIgnored("# comment", isDirectory: false))
    }

    @Test func globStarsStayInsideComponents() {
        let rules = IgnoreRules(patterns: ["a/*.md", "deep/**/x.md"])
        #expect(rules.isIgnored("a/b.md", isDirectory: false))
        #expect(!rules.isIgnored("a/b/c.md", isDirectory: false))
        #expect(rules.isIgnored("deep/1/2/x.md", isDirectory: false))
    }

    @Test func ancestorsAreChecked() {
        let rules = IgnoreRules.default
        #expect(rules.isIgnoredWithAncestors(".git/objects/ab", isDirectory: false))
        #expect(!rules.isIgnoredWithAncestors("notes/a.md", isDirectory: false))
    }

    @Test func unicodeIsComparedByNormalizedScalars() {
        let rules = IgnoreRules(patterns: ["Úkoly"])
        #expect(rules.isIgnored("U\u{301}koly", isDirectory: true))  // decomposed spelling
        #expect(!rules.isIgnored("Ukoly", isDirectory: true))
    }
}

@Suite struct VaultPathTests {
    @Test func descendantIsPerComponentNotPerCharacter() {
        #expect(VaultPath.isDescendant("a/b", of: "a"))
        #expect(VaultPath.isDescendant("a", of: "a"))
        #expect(!VaultPath.isDescendant("ab", of: "a"))
        #expect(VaultPath.isDescendant("anything", of: ""))
    }

    @Test func descendantUsesScalarsAfterNFC() {
        // "e" is not a prefix of "é" (decomposed "e" + U+0301), though the grapheme "é" starts with "e" scalar.
        #expect(!VaultPath.isDescendant("e\u{301}/x", of: "e"))
        #expect(VaultPath.isDescendant("e\u{301}/x", of: "\u{E9}"))
        #expect(VaultPath.isDescendant("\u{E9}/x", of: "e\u{301}"))
    }

    @Test func helpers() {
        #expect(VaultPath.parent(of: "a/b/c.md") == "a/b")
        #expect(VaultPath.parent(of: "c.md") == "")
        #expect(VaultPath.name(of: "a/b/c.md") == "c.md")
        #expect(VaultPath.join("", "a") == "a")
        #expect(VaultPath.join("a", "b") == "a/b")
    }
}
