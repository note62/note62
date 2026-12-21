import Foundation
import Testing

@testable import VaultKit

@Suite struct NoteLinkTests {
    private static let idText = "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d"
    private let id = UUID(uuidString: idText)!

    private func link(_ text: String) -> NoteLink? {
        URL(string: text).flatMap { NoteLink(url: $0) }
    }

    /// A link with the vault ID and `query` after it.
    private func link(path query: String) -> NoteLink? {
        link("note62://open?id=\(Self.idText)&path=\(query)")
    }

    @Test func parsesAValidLink() {
        let parsed = link(path: "Projects/Plan.md")
        #expect(parsed == NoteLink(vaultID: id, path: "Projects/Plan.md"))
        #expect(parsed?.vaultID == id)
        #expect(parsed?.path == "Projects/Plan.md")
    }

    @Test func schemeAndHostIgnoreLetterCase() {
        #expect(link("NOTE62://OPEN?id=\(Self.idText)&path=a.md")?.path == "a.md")
    }

    @Test func decodesSpacesDiacriticsAndSlashes() {
        #expect(link(path: "Sport/Kolo%20%F0%9F%9A%B2.md")?.path == "Sport/Kolo 🚲.md")
        // An encoded slash is a separator of the path as well.
        #expect(link(path: "Sport%2FKolo.md")?.path == "Sport/Kolo.md")
    }

    @Test func plusIsNotASpace() {
        #expect(link(path: "a+b.md")?.path == "a+b.md")
    }

    @Test func composedAndDecomposedSpellingsGiveTheSameLink() {
        let composed = link(path: "Caf%C3%A9.md")
        #expect(composed != nil)
        #expect(composed == link(path: "Cafe%CC%81.md"))
    }

    @Test func parsesTheVaultIDCaseInsensitively() {
        #expect(link("note62://open?id=0A1B2C3D-4E5F-4A6B-8C7D-9E0F1A2B3C4D&path=a.md")?.vaultID == id)
        #expect(link("note62://open?path=a.md&id=\(Self.idText)")?.vaultID == id)
    }

    /// The vault ID is the only way a link names its vault (#1026): a link with a name only is not valid.
    @Test func aLinkWithoutTheVaultIDIsRefused() {
        #expect(link("note62://open?vault=Work&path=a.md") == nil)
        #expect(link("note62://open?path=a.md") == nil)
    }

    @Test func malformedOrRepeatedIDsAreRefused() {
        #expect(link("note62://open?id=nope&path=a.md") == nil)
        #expect(link("note62://open?id=&path=a.md") == nil)
        #expect(link("note62://open?id&path=a.md") == nil)
        #expect(link("note62://open?id=\(Self.idText)&id=\(Self.idText)&path=a.md") == nil)
        // A valid ID does not excuse an invalid path.
        #expect(link(path: "../a.md") == nil)
    }

    @Test func urlStringWritesTheIDAndThePathAndRoundTrips() throws {
        let original = try #require(NoteLink(vaultID: id, path: "Sport/Kolo & 🚲 (1)?.md"))
        let text = original.urlString
        #expect(text.hasPrefix("note62://open?id=\(Self.idText)&path=Sport/Kolo%20%26"))
        #expect(text.unicodeScalars.allSatisfy { $0.isASCII })
        #expect(!text.contains(" "))
        #expect(link(text) == original)
        #expect(NoteLink(vaultID: id, path: "a.md")?.urlString == "note62://open?id=\(Self.idText)&path=a.md")
    }

    @Test func missingOrEmptyParametersAreRefused() {
        #expect(link("note62://open") == nil)
        #expect(link("note62://open?") == nil)
        #expect(link("note62://open?id=\(Self.idText)") == nil)
        #expect(link(path: "") == nil)
        #expect(link("note62://open?id=\(Self.idText)&path") == nil)
    }

    @Test func otherHostsAndSchemesAreRefused() {
        let query = "?id=\(Self.idText)&path=a.md"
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

    @Test func invalidPercentEncodingIsRefused() {
        #expect(link(path: "%FF.md") == nil)
    }

    @Test func repeatedParametersAreRefused() {
        #expect(link(path: "a.md&path=b.md") == nil)
    }

    @Test func otherParametersAreIgnored() {
        #expect(link(path: "a.md&x=1&line=3")?.path == "a.md")
        // `vault` is no parameter of the link any more: like any other, it changes nothing.
        #expect(link(path: "a.md&vault=Work") == NoteLink(vaultID: id, path: "a.md"))
    }

    @Test func pathsLeavingTheVaultAreRefused() {
        let paths = [
            "../secret.md", "a/../../secret.md", "a/..", "..", ".", "./a.md", "a/./b.md",
            "%2e%2e/secret.md", "a/%2E%2E/b.md", "..%2Fsecret.md", "/etc/passwd", "%2Fetc%2Fpasswd",
            "//host/share", "a//b.md", "a/", "a%5Cb.md", "..%5Csecret.md", "a%00.md", "a%0Ab.md",
        ]
        for path in paths {
            #expect(link(path: path) == nil, "\(path)")
        }
    }

    @Test func symbolicLinksAreNotFollowedByTheLinkItself() {
        // A symbolic link is a name like any other here; the vault tree leaves symbolic links out and
        // `Vault.url(for:)` refuses them, so a link that names one finds no note (see the handler of the app).
        #expect(link(path: "link/outside.md")?.path == "link/outside.md")
    }

    @Test func invalidValuesGiveNoLink() {
        #expect(NoteLink(vaultID: id, path: "") == nil)
        #expect(NoteLink(vaultID: id, path: "../a.md") == nil)
        #expect(NoteLink(vaultID: id, path: "/a.md") == nil)
        #expect(NoteLink(vaultID: id, path: "a\u{0}.md") == nil)
    }
}
