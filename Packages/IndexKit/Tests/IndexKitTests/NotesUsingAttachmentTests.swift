import Foundation
import Testing
import VaultKit

@testable import IndexKit

/// Which notes use an attachment (docs/09, the status bar of an open attachment): a wikilink, an embed and a Markdown
/// link count, each note once; a locked note and a note of an excluded folder are not there.
@Suite struct NotesUsingAttachmentTests {
    @Test func countsWikilinkEmbedAndMarkdownLinkOncePerNote() async throws {
        let env = try TestVault()
        try env.write("A.md", "# A\n\n![[foto.png]] a znovu [[foto.png]].\n")
        try env.write("Slozka/B.md", "# B\n\n![](../attachments/foto.png)\n")
        try env.write("C.md", "# C\n\n[foto](attachments/foto.png)\n")
        try env.write("D.md", "# D\n\n[[other.png]]\n")
        try env.write("E.md", "# E\n\nBez příloh.\n")
        try env.writeData("attachments/foto.png", Data([1]))
        try env.writeData("attachments/other.png", Data([2]))
        let index = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: index).sync()

        let users = try await index.notesUsing(attachment: "attachments/foto.png")
        #expect(users.map(\.path) == ["A.md", "C.md", "Slozka/B.md"])
        #expect(try await index.notesUsing(attachment: "attachments/other.png").map(\.path) == ["D.md"])
        #expect(try await index.notesUsing(attachment: "attachments/missing.png").isEmpty)
    }

    @Test func leavesOutLockedAndExcludedNotes() async throws {
        let env = try TestVault()
        try env.write(".note62/settings.json", #"{"ignore":["Soukrome/"]}"#)
        env.vault = try Vault.open(at: env.root)
        try env.write("Verejna.md", "# Veřejná\n\n![[foto.png]]\n")
        try env.write("Soukrome/Skryta.md", "# Skrytá\n\n![[foto.png]]\n")
        try env.writeData("Zamcena.md.n62lock", Data("[[foto.png]]".utf8))
        try env.writeData("attachments/foto.png", Data([1]))
        let index = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: index).sync()

        #expect(try await index.notesUsing(attachment: "attachments/foto.png").map(\.path) == ["Verejna.md"])
    }
}
