import Foundation
import Testing

@testable import VaultKit

@Suite struct NoteLinkTests {
    private static let idText = "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d"
    private let id = UUID(uuidString: idText)!

    private func link(_ text: String) -> NoteLink? {
        URL(string: text).flatMap { NoteLink(url: $0) }
    }

    /// A link with the vault ID and `query` as the note ID.
    private func link(note query: String) -> NoteLink? {
        link("note62://open?vault=\(Self.idText)&note=\(query)")
    }

    @Test func parsesAValidLink() {
        let parsed = link(note: "7f3c2a10-1111-4222-8333-944455556666")
        #expect(parsed == NoteLink(vaultID: id, noteID: "7f3c2a10-1111-4222-8333-944455556666"))
        #expect(parsed?.vaultID == id)
        #expect(parsed?.noteID == "7f3c2a10-1111-4222-8333-944455556666")
    }

    @Test func schemeAndHostIgnoreLetterCase() {
        #expect(link("NOTE62://OPEN?vault=\(Self.idText)&note=a")?.noteID == "a")
    }

    /// The note ID is any text of one line (docs/02) and is compared exactly: case and spelling are kept.
    @Test func theNoteIDIsKeptAsWritten() {
        #expect(link(note: "Plan%20%F0%9F%9A%B2")?.noteID == "Plan 🚲")
        #expect(link(note: "a%2Fb")?.noteID == "a/b")
        #expect(link(note: "a+b")?.noteID == "a+b")
        #expect(link(note: "007")?.noteID == "007")
        #expect(link(note: "ABC")?.noteID != link(note: "abc")?.noteID)
    }

    @Test func parsesTheVaultIDCaseInsensitively() {
        #expect(link("note62://open?vault=0A1B2C3D-4E5F-4A6B-8C7D-9E0F1A2B3C4D&note=a")?.vaultID == id)
        #expect(link("note62://open?note=a&vault=\(Self.idText)")?.vaultID == id)
    }

    /// The only form of the link names the note by its ID (#1030): the old form with a path opens nothing.
    @Test func theOldFormWithAPathIsRefused() {
        #expect(link("note62://open?id=\(Self.idText)&path=a.md") == nil)
        #expect(link("note62://open?vault=\(Self.idText)&path=a.md") == nil)
        #expect(link("note62://open?id=\(Self.idText)&note=a") == nil)
    }

    @Test func malformedOrRepeatedIDsAreRefused() {
        #expect(link("note62://open?vault=nope&note=a") == nil)
        #expect(link("note62://open?vault=Work&note=a") == nil)
        #expect(link("note62://open?vault=&note=a") == nil)
        #expect(link("note62://open?vault&note=a") == nil)
        #expect(link("note62://open?vault=\(Self.idText)&vault=\(Self.idText)&note=a") == nil)
        #expect(link(note: "a&note=b") == nil)
    }

    @Test func emptyOrMultiLineNoteIDsAreRefused() {
        #expect(link(note: "") == nil)
        #expect(link("note62://open?vault=\(Self.idText)&note") == nil)
        #expect(link(note: "a%0Ab") == nil)
        #expect(link(note: "a%00") == nil)
        #expect(link(note: "a%E2%80%A8b") == nil)
        #expect(link(note: "%FF") == nil)
        #expect(NoteLink(vaultID: id, noteID: "") == nil)
        #expect(NoteLink(vaultID: id, noteID: "a\nb") == nil)
    }

    @Test func urlStringWritesBothIDsAndRoundTrips() throws {
        let original = try #require(NoteLink(vaultID: id, noteID: "Kolo & 🚲 (1)?/#=%+"))
        let text = original.urlString
        #expect(text.hasPrefix("note62://open?vault=\(Self.idText)&note=Kolo%20%26"))
        #expect(text.unicodeScalars.allSatisfy { $0.isASCII })
        #expect(!text.contains(" "))
        #expect(link(text) == original)
        #expect(NoteLink(vaultID: id, noteID: "a-1")?.urlString == "note62://open?vault=\(Self.idText)&note=a-1")
    }

    @Test func missingParametersAreRefused() {
        #expect(link("note62://open") == nil)
        #expect(link("note62://open?") == nil)
        #expect(link("note62://open?vault=\(Self.idText)") == nil)
        #expect(link("note62://open?note=a") == nil)
    }

    @Test func otherHostsAndSchemesAreRefused() {
        let query = "?vault=\(Self.idText)&note=a"
        #expect(link("note62://new\(query)") == nil)
        #expect(link("note62://daily") == nil)
        #expect(link("note62://app/index.html") == nil)
        #expect(link("note62://vault/a.md") == nil)
        #expect(link("note62://openx\(query)") == nil)
        #expect(link("note62://open/extra\(query)") == nil)
        #expect(link("note62://user@open\(query)") == nil)
        #expect(link("note62://open:80\(query)") == nil)
        #expect(link("https://open\(query)") == nil)
        #expect(link("note62:open\(query)") == nil)
    }

    @Test func otherParametersAreIgnored() {
        #expect(link(note: "a&x=1&line=3") == NoteLink(vaultID: id, noteID: "a"))
        #expect(link(note: "a&path=b.md") == NoteLink(vaultID: id, noteID: "a"))
    }
}
