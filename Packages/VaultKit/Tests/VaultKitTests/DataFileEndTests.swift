import Foundation
import Testing

@testable import VaultKit

/// A data file (JSON, YAML, #832) is stored byte for byte as the editor has it, with the lines at its end; a note
/// still ends with exactly one line break.
@Suite struct DataFileEndTests {
    private func makeVault() throws -> Vault {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("data-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try Vault.open(at: folder)
    }

    private func bytes(_ vault: Vault, _ path: String) throws -> [UInt8] {
        Array(try Data(contentsOf: try vault.url(for: path)))
    }

    @Test func yamlKeepsBlankLinesAtTheEnd() throws {
        let vault = try makeVault()
        let text = "text: |+\n  keep\n\n\n"
        try vault.writeNote(text, to: "a.yaml")
        #expect(try bytes(vault, "a.yaml") == Array(text.utf8))
        // saved again over the existing file, the way the editor does it
        let more = text + "\n"
        try vault.writeNote(more, to: "a.yaml", ifUnchangedFrom: text)
        #expect(try bytes(vault, "a.yaml") == Array(more.utf8))
        try vault.writeNote("a: 1", to: "a.yaml", ifUnchangedFrom: more)
        #expect(try bytes(vault, "a.yaml") == Array("a: 1".utf8))
    }

    @Test func jsonKeepsItsEndAsItIs() throws {
        let vault = try makeVault()
        for text in ["{}\n\n", "{}", "{}\n"] {
            try vault.writeNote(text, to: "b.json")
            #expect(try bytes(vault, "b.json") == Array(text.utf8))
        }
    }

    @Test func aDataFileKeepsItsLineEndingsLikeANote() throws {
        let vault = try makeVault()
        try vault.createFile(Data("a: 1\r\n".utf8), at: "c.yml")
        try vault.writeNote("a: 1\n\n\n", to: "c.yml")
        #expect(try bytes(vault, "c.yml") == Array("a: 1\r\n\r\n\r\n".utf8))
    }

    @Test func mixedLineEndingsAreRestoredAlsoForALastLineWithoutABreak() throws {
        let vault = try makeVault()
        try vault.createFile(Data("a: 1\r\nb: 2\nc: 3".utf8), at: "m.yaml")
        try vault.writeNote("a: 1\nb: 2\nc: 4", to: "m.yaml")
        #expect(try bytes(vault, "m.yaml") == Array("a: 1\r\nb: 2\nc: 4".utf8))
        try vault.writeNote("a: 1\nb: 2\nc: 4\nd: 5", to: "m.yaml")
        #expect(try bytes(vault, "m.yaml") == Array("a: 1\r\nb: 2\nc: 4\r\nd: 5".utf8))
    }

    @Test func aNoteStillEndsWithOneLineBreak() throws {
        let vault = try makeVault()
        try vault.writeNote("# A\n\n\n", to: "n.md")
        #expect(try bytes(vault, "n.md") == Array("# A\n".utf8))
    }

    @Test func normalizationDependsOnThePath() {
        #expect(NoteText.normalized("a\n\n\n", at: "x.json") == "a\n\n\n")
        #expect(NoteText.normalized("a\r\n\r\n", at: "x.yml") == "a\n\n")
        #expect(NoteText.normalized("a\n\n\n", at: "x.md") == "a\n")
    }

    @Test func aSaveOfTheSameTextWritesNothingNew() throws {
        let vault = try makeVault()
        let text = "a: |+\n  b\n\n"
        try vault.writeNote(text, to: "d.yaml")
        let before = try vault.url(for: "d.yaml").resourceValues(forKeys: [.contentModificationDateKey])
        try vault.writeNote(text, to: "d.yaml", ifUnchangedFrom: text)
        let after = try vault.url(for: "d.yaml").resourceValues(forKeys: [.contentModificationDateKey])
        #expect(before.contentModificationDate == after.contentModificationDate)
    }
}
