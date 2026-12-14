import Foundation
import Testing

@testable import SharedUI

/// The `url(…)` of a style without quotes ends at its closing parenthesis: a comma or a semicolon in it is part of
/// the file name (CSS does not end an unquoted URL there), so protection must find the whole file.
@Suite struct VaultURLStyleTests {
    @Test(arguments: ["attachments/a,b.png", "attachments/a;b.png"])
    func anUnquotedStyleURLKeepsCommasAndSemicolons(_ path: String) {
        let markdown = "<div style=\"background-image:url(note62://vault/\(path))\">photo</div>\n"
        let tree = AttachmentLinkDestinationTests().tree(with: [path])
        let found = AttachmentProtection.attachments(
            in: markdown, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        #expect(found == [path])
    }

    @Test func aStyleWithTwoURLsFindsBoth() {
        let markdown =
            "<div style=\"background:url(note62://vault/attachments/a.png),url(note62://vault/attachments/b.png)\">"
            + "x</div>\n"
        let paths = ["attachments/a.png", "attachments/b.png"]
        let tree = AttachmentLinkDestinationTests().tree(with: paths)
        let found = AttachmentProtection.attachments(
            in: markdown, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        #expect(found.sorted() == paths)
    }

    @Test(arguments: [
        (#"attachments/photo\(1\).png"#, "attachments/photo(1).png"),
        (#"attachments/a\ b.png"#, "attachments/a b.png"),
        (#"attachments/\31 .png"#, "attachments/1.png"),
    ])
    func anEscapeInAStyleURLIsRead(_ written: String, _ path: String) {
        let markdown = "<div style=\"background-image:url(note62://vault/\(written))\">photo</div>\n"
        let tree = AttachmentLinkDestinationTests().tree(with: [path])
        let found = AttachmentProtection.attachments(
            in: markdown, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        #expect(found == [path])
    }

    @Test func cssUnescapingReadsHexAndCharacterEscapes() {
        #expect(HTMLVaultURLs.cssUnescaped(#"a\(b\29 c\0"#) == "a(b)c\u{FFFD}")
    }

    @Test(arguments: [#"url(note62\3a //vault/attachments/photo.png)"#, #"url( "note\36 2://vault/attachments/photo.png")"#])
    func anEscapedSchemeInAStyleIsFound(_ style: String) {
        let markdown = "<div style='background-image:\(style)'>photo</div>\n"
        let path = "attachments/photo.png"
        let tree = AttachmentLinkDestinationTests().tree(with: [path])
        let found = AttachmentProtection.attachments(
            in: markdown, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        #expect(found == [path])
    }

    /// Every parenthesis of a long URL of another scheme is a place a URL may start: each is rejected by its scheme,
    /// not read to the end of the style again.
    @Test func manyParenthesesInAnotherURLAreReadOnce() {
        let markdown = "<div style=\"background:url('https://example.com/"
            + String(repeating: "(", count: 20000) + "?x=1&y=2')\">x</div>\n"
        let tree = AttachmentLinkDestinationTests().tree(with: [])
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            _ = AttachmentProtection.attachments(
                in: markdown, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        }
        #expect(elapsed < .seconds(2))
    }

    /// The page of the preview is `note62://app/…`: a URL without the scheme (`//vault/…`) shows a file of the vault.
    @Test(arguments: [
        "<img src=\"//vault/attachments/photo.png\">\n",
        "<div style=\"background:url(//vault/attachments/photo.png)\">x</div>\n",
        "<img srcset=\"//vault/attachments/photo.png 2x\">\n",
        "![photo](//vault/attachments/photo.png)\n",
    ])
    func aSchemeRelativeVaultURLIsFound(_ markdown: String) {
        let path = "attachments/photo.png"
        let tree = AttachmentLinkDestinationTests().tree(with: [path])
        let found = AttachmentProtection.attachments(
            in: markdown, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        #expect(found == [path])
    }

    @Test func aVaultHostInsideAnotherURLIsNotAFileOfTheVault() {
        let markdown = "<div style=\"background:url(https://vault/attachments/photo.png)\">x</div>\n"
        let path = "attachments/photo.png"
        let tree = AttachmentLinkDestinationTests().tree(with: [path])
        let found = AttachmentProtection.attachments(
            in: markdown, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        #expect(found.isEmpty)
    }

    @Test(arguments: [
        "<img src=\"note62://vault/attachments/pho&#10;to.png\">\n",
        "<img src=\"note&#10;62://vault/attachments/photo.png\">\n",
        "<img src=\"&#9;no&#13;te62:/&#10;/vault/attachments/photo.png\">\n",
    ])
    func aLineBreakInAnAttributeURLIsDroppedAsTheBrowserDoes(_ markdown: String) {
        let path = "attachments/photo.png"
        let tree = AttachmentLinkDestinationTests().tree(with: [path])
        let found = AttachmentProtection.attachments(
            in: markdown, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        #expect(found == [path])
    }
}
