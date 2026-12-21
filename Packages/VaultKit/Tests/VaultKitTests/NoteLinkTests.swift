import Foundation
import Testing

@testable import VaultKit

@Suite struct NoteLinkTests {
    private func link(_ text: String) -> NoteLink? {
        URL(string: text).flatMap { NoteLink(url: $0) }
    }

    @Test func parsesAValidLink() {
        let parsed = link("note62://open?vault=Work&path=Projects/Plan.md")
        #expect(parsed == NoteLink(vault: "Work", path: "Projects/Plan.md"))
        #expect(parsed?.vault == "Work")
        #expect(parsed?.path == "Projects/Plan.md")
    }

    @Test func schemeAndHostIgnoreLetterCase() {
        #expect(link("NOTE62://OPEN?vault=V&path=a.md")?.path == "a.md")
    }

    @Test func decodesSpacesDiacriticsAndSlashes() {
        let parsed = link("note62://open?vault=M%C5%AFj%20vault&path=Sport/Kolo%20%F0%9F%9A%B2.md")
        #expect(parsed?.vault == "Můj vault")
        #expect(parsed?.path == "Sport/Kolo 🚲.md")
        // An encoded slash is a separator of the path as well.
        #expect(link("note62://open?vault=V&path=Sport%2FKolo.md")?.path == "Sport/Kolo.md")
    }

    @Test func plusIsNotASpace() {
        #expect(link("note62://open?vault=V&path=a+b.md")?.path == "a+b.md")
    }

    @Test func composedAndDecomposedSpellingsGiveTheSameLink() {
        let composed = link("note62://open?vault=V&path=Caf%C3%A9.md")
        let decomposed = link("note62://open?vault=V&path=Cafe%CC%81.md")
        #expect(composed != nil)
        #expect(composed == decomposed)
        #expect(link("note62://open?vault=Caf%C3%A9&path=a.md")?.names(vault: "Cafe\u{301}") == true)
    }

    @Test func parsesTheVaultIDCaseInsensitivelyWithAnOptionalName() throws {
        let id = try #require(UUID(uuidString: "0A1B2C3D-4E5F-4A6B-8C7D-9E0F1A2B3C4D"))
        let lower = link("note62://open?id=0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d&path=a.md")
        let upper = link("note62://open?id=0A1B2C3D-4E5F-4A6B-8C7D-9E0F1A2B3C4D&path=a.md&vault=Work")
        #expect(lower?.vaultID == id)
        #expect(lower?.vault == nil)
        #expect(upper?.vaultID == id)
        #expect(upper?.vault == "Work")
        #expect(link("note62://open?vault=Work&path=a.md")?.vaultID == nil)
    }

    @Test func malformedOrRepeatedIDsAreRefused() {
        #expect(link("note62://open?id=nope&path=a.md") == nil)
        #expect(link("note62://open?id=&path=a.md&vault=Work") == nil)
        let one = "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d"
        #expect(link("note62://open?id=\(one)&id=\(one)&path=a.md") == nil)
        // A valid ID does not excuse an invalid name or path.
        #expect(link("note62://open?id=\(one)&path=../a.md") == nil)
        #expect(link("note62://open?id=\(one)&path=a.md&vault=%20") == nil)
    }

    @Test func urlStringWritesOnlyTheIDWhenThereIsOneAndRoundTrips() throws {
        let id = try #require(UUID(uuidString: "0A1B2C3D-4E5F-4A6B-8C7D-9E0F1A2B3C4D"))
        let both = try #require(NoteLink(vaultID: id, vault: "Můj vault", path: "Sport/Kolo.md"))
        #expect(
            both.urlString
                == "note62://open?id=0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d&path=Sport/Kolo.md")
        #expect(link(both.urlString) == NoteLink(vaultID: id, vault: nil, path: "Sport/Kolo.md"))
        let idOnly = try #require(NoteLink(vaultID: id, vault: nil, path: "a.md"))
        #expect(link(idOnly.urlString) == idOnly)
        #expect(NoteLink(vault: "Work", path: "a.md")?.urlString == "note62://open?vault=Work&path=a.md")
        #expect(NoteLink(vaultID: nil, vault: nil, path: "a.md") == nil)
    }

    @Test func vaultNameIsComparedIgnoringCase() {
        let parsed = link("note62://open?vault=Work&path=a.md")
        #expect(parsed?.names(vault: "work") == true)
        #expect(parsed?.names(vault: "Home") == false)
    }

    @Test func missingOrEmptyParametersAreRefused() {
        #expect(link("note62://open") == nil)
        #expect(link("note62://open?") == nil)
        #expect(link("note62://open?vault=V") == nil)
        #expect(link("note62://open?path=a.md") == nil)
        #expect(link("note62://open?vault=&path=a.md") == nil)
        #expect(link("note62://open?vault=V&path=") == nil)
        #expect(link("note62://open?vault=%20%20&path=a.md") == nil)
        #expect(link("note62://open?vault&path=a.md") == nil)
    }

    @Test func otherHostsAndSchemesAreRefused() {
        #expect(link("note62://new?vault=V&path=a.md") == nil)
        #expect(link("note62://daily") == nil)
        #expect(link("note62://app/index.html") == nil)
        #expect(link("note62://vault/a.md") == nil)
        #expect(link("note62://openx?vault=V&path=a.md") == nil)
        #expect(link("note62://open/extra?vault=V&path=a.md") == nil)
        #expect(link("note62://user@open?vault=V&path=a.md") == nil)
        #expect(link("note62://open:80?vault=V&path=a.md") == nil)
        #expect(link("https://open?vault=V&path=a.md") == nil)
        #expect(link("note62:open?vault=V&path=a.md") == nil)
    }

    @Test func invalidPercentEncodingIsRefused() {
        #expect(link("note62://open?vault=V&path=%FF.md") == nil)
    }

    @Test func repeatedParametersAreRefused() {
        #expect(link("note62://open?vault=A&vault=B&path=a.md") == nil)
        #expect(link("note62://open?vault=A&path=a.md&path=b.md") == nil)
    }

    @Test func otherParametersAreIgnored() {
        #expect(link("note62://open?vault=V&path=a.md&x=1&line=3")?.path == "a.md")
    }

    @Test func pathsLeavingTheVaultAreRefused() {
        let paths = [
            "../secret.md", "a/../../secret.md", "a/..", "..", ".", "./a.md", "a/./b.md",
            "%2e%2e/secret.md", "a/%2E%2E/b.md", "..%2Fsecret.md", "/etc/passwd", "%2Fetc%2Fpasswd",
            "//host/share", "a//b.md", "a/", "a%5Cb.md", "..%5Csecret.md", "a%00.md", "a%0Ab.md",
        ]
        for path in paths {
            #expect(link("note62://open?vault=V&path=\(path)") == nil, "\(path)")
        }
    }

    @Test func symbolicLinksAreNotFollowedByTheLinkItself() {
        // A symbolic link is a name like any other here; the vault tree leaves symbolic links out and
        // `Vault.url(for:)` refuses them, so a link that names one finds no note (see the handler of the app).
        #expect(link("note62://open?vault=V&path=link/outside.md")?.path == "link/outside.md")
    }

    @Test func roundTripsThroughItsText() throws {
        let original = try #require(NoteLink(vault: "Můj vault", path: "Sport/Kolo & 🚲 (1)?.md"))
        let text = original.urlString
        #expect(text.unicodeScalars.allSatisfy { $0.isASCII })
        #expect(!text.contains(" "))
        #expect(link(text) == original)
        #expect(text.hasPrefix("note62://open?vault=M%C5%AFj%20vault&path=Sport/Kolo%20%26"))
    }

    @Test func invalidValuesGiveNoLink() {
        #expect(NoteLink(vault: "", path: "a.md") == nil)
        #expect(NoteLink(vault: "V", path: "../a.md") == nil)
        #expect(NoteLink(vault: "V", path: "/a.md") == nil)
        #expect(NoteLink(vault: "V\n", path: "a.md")?.vault == "V")
        #expect(NoteLink(vault: "V\u{0}x", path: "a.md") == nil)
    }
}
