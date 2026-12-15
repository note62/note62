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

    @Test(arguments: [
        #"url(note62\3a //vault/attachments/photo.png)"#, #"url( "note\36 2://vault/attachments/photo.png")"#,
    ])
    func anEscapedSchemeInAStyleIsFound(_ style: String) {
        let markdown = "<div style='background-image:\(style)'>photo</div>\n"
        let path = "attachments/photo.png"
        let tree = AttachmentLinkDestinationTests().tree(with: [path])
        let found = AttachmentProtection.attachments(
            in: markdown, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        #expect(found == [path])
    }

    /// A backslash and a line break inside a quoted CSS string is a line continuation: CSS drops both, so the style
    /// shows `attachments/photo.png`. The break is written as a character reference in the attribute.
    @Test(arguments: ["pho\\&#10;to", "pho\\&#13;&#10;to", "pho\\&#12;to", "no\\&#10;te62://vault/attachments/photo"])
    func aLineContinuationInAQuotedStyleURLIsDropped(_ written: String) {
        let url = written.hasPrefix("no") ? written : "note62://vault/attachments/" + written
        let markdown = "<div style=\"background-image:url('\(url).png')\">photo</div>\n"
        let path = "attachments/photo.png"
        let tree = AttachmentLinkDestinationTests().tree(with: [path])
        let found = AttachmentProtection.attachments(
            in: markdown, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        #expect(found == [path])
    }

    @Test func cssUnescapingDropsALineContinuation() {
        #expect(HTMLVaultURLs.cssUnescaped("a\\\nb\\\r\nc") == "abc")
    }

    /// The preview resolves the whole destination of an image, so a `#` in it is part of the file name.
    @Test func aHashInAnImageDestinationIsPartOfItsFileName() {
        let path = "attachments/photo#1.png"
        let tree = AttachmentLinkDestinationTests().tree(with: [path])
        for markdown in ["![](attachments/photo#1.png)\n", "![](attachments/photo%231.png)\n"] {
            let found = AttachmentProtection.attachments(
                in: markdown, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
            #expect(found == [path], "\(markdown)")
        }
    }

    @Test func aRedirectedImageWithAHashInItsNameIsRewrittenOnce() {
        let path = "attachments/photo#1.png"
        let tree = AttachmentLinkDestinationTests().tree(with: [path, "attachments/photo"])
        let redirect = AttachmentProtection.redirectedText(
            "![](attachments/photo#1.png)\n", of: "Note.md", tree: tree, renames: [path: "copy.png"])
        #expect(redirect == .rewritten("![](attachments/copy.png)\n"))
    }

    /// A character reference that stands for `#` in an image destination is part of the file name, as the literal `#` is.
    @Test func aHashReferenceInAnImageDestinationDoesNotStartAFragment() {
        let path = "attachments/a#1.png"
        let tree = AttachmentLinkDestinationTests().tree(with: [path])
        for written in ["a&#35;1.png", "a&num;1.png", "a&#x23;1.png"] {
            let redirect = AttachmentProtection.redirectedText(
                "![](attachments/\(written))\n", of: "Note.md", tree: tree, renames: [path: "a#1-2.png"])
            #expect(redirect == .rewritten("![](attachments/a%231-2.png)\n"), "\(written)")
        }
    }

    /// A decoded Markdown path keeps its spaces at the ends (`%20photo.png` is ` photo.png`), as the preview reads it.
    @Test func aSpaceAtTheStartOfAnImageNameIsPartOfIt() {
        let tree = AttachmentLinkDestinationTests().tree(with: [" photo.png"], decoys: ["photo.png"])
        let found = AttachmentProtection.attachments(
            in: "![](%20photo.png)\n", of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        #expect(found == [" photo.png"])
    }

    /// The image shows its whole destination: a moved file named by the part up to the `#` does not rewrite it.
    @Test func anImageIsNotRedirectedByTheFileItDoesNotShow() {
        let tree = AttachmentLinkDestinationTests().tree(with: ["attachments/photo.png#1.png", "attachments/photo.png"])
        let redirect = AttachmentProtection.redirectedText(
            "![](attachments/photo.png#1.png)\n", of: "Note.md", tree: tree,
            renames: ["attachments/photo.png": "photo-2.png"])
        #expect(redirect == .unchanged)
    }

    /// A link opens the part up to the `#`: a moved file named by its whole destination does not rewrite it.
    @Test func aLinkIsNotRedirectedByTheFileItDoesNotOpen() {
        let tree = AttachmentLinkDestinationTests().tree(with: ["attachments/photo.png#1.png", "attachments/photo.png"])
        let redirect = AttachmentProtection.redirectedText(
            "[x](attachments/photo.png#1.png)\n", of: "Note.md", tree: tree,
            renames: ["attachments/photo.png#1.png": "whole-2.png"])
        #expect(redirect == .unchanged)
    }

    /// Where both readings name a moved file, an image follows the whole destination (as the preview shows it) and
    /// a link the part up to the `#`.
    @Test func overlappingReadingsAreRedirectedTheWayThePreviewReadsThem() {
        let whole = "attachments/photo.png#1.png"
        let cut = "attachments/photo.png"
        let tree = AttachmentLinkDestinationTests().tree(with: [whole, cut])
        let renames = [whole: "whole-2.png", cut: "photo-2.png"]
        let image = AttachmentProtection.redirectedText(
            "![](attachments/photo.png#1.png)\n", of: "Note.md", tree: tree, renames: renames)
        #expect(image == .rewritten("![](attachments/whole-2.png)\n"))
        let link = AttachmentProtection.redirectedText(
            "[x](attachments/photo.png#1.png)\n", of: "Note.md", tree: tree, renames: renames)
        #expect(link == .rewritten("[x](attachments/photo-2.png#1.png)\n"))
        let multiline = AttachmentProtection.redirectedText(
            "![x](\nattachments/photo.png#1.png)\n", of: "Note.md", tree: tree, renames: renames)
        #expect(multiline == .rewritten("![x](\nattachments/whole-2.png)\n"))
    }

    /// Every parenthesis of a long URL of another scheme is a place a URL may start: each is rejected by its scheme,
    /// not read to the end of the style again.
    @Test func manyParenthesesInAnotherURLAreReadOnce() {
        let markdown =
            "<div style=\"background:url('https://example.com/"
            + String(repeating: "(", count: 20000) + "?x=1&y=2')\">x</div>\n"
        let tree = AttachmentLinkDestinationTests().tree(with: [])
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            _ = AttachmentProtection.attachments(
                in: markdown, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        }
        #expect(elapsed < .seconds(2))
    }

    /// The page of the preview is `note62://app/…`: a URL without the scheme (`//vault/…`) in raw HTML shows a file of
    /// the vault. In Markdown the renderer reads it as a path (`aProtocolRelativeVaultPathIsNotAVaultURL`).
    @Test(arguments: [
        "<img src=\"//vault/attachments/photo.png\">\n",
        "<div style=\"background:url(//vault/attachments/photo.png)\">x</div>\n",
        "<img srcset=\"//vault/attachments/photo.png 2x\">\n",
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

    /// An image whose destination starts with `#` shows the file `#photo.png`; for a link it is an anchor.
    @Test func anImageWhoseDestinationStartsWithAHashIsAFile() {
        let path = "attachments/#photo.png"
        let tree = AttachmentLinkDestinationTests().tree(with: [path, "#photo.png"])
        func found(_ markdown: String) -> [String] {
            AttachmentProtection.attachments(
                in: markdown, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        }
        #expect(found("![](#photo.png)\n") == ["#photo.png"])
        #expect(found("[x](#photo.png)\n").isEmpty)
    }

    private func redirect(_ markdown: String, _ paths: [String]) -> AttachmentProtection.Redirect {
        let tree = AttachmentLinkDestinationTests().tree(with: paths)
        return AttachmentProtection.redirectedText(
            markdown, of: "Note.md", tree: tree,
            renames: Dictionary(uniqueKeysWithValues: paths.map { ($0, "copy.png") }))
    }

    @Test func aDefinitionSharedByAnImageAndALinkIsNotRewrittenForOneOfThem() {
        let paths = ["attachments/photo.png#1.png", "attachments/photo.png"]
        let shared = "![a][pic] and [b][pic]\n\n[pic]: attachments/photo.png#1.png\n"
        #expect(redirect(shared, paths) == .invalid)
        // Used by images only: the whole destination is the file. By links only: the file before the `#`.
        let images = "![a][pic]\n\n[pic]: attachments/photo.png#1.png\n"
        #expect(redirect(images, paths) == .rewritten("![a][pic]\n\n[pic]: attachments/copy.png\n"))
        let links = "[b][pic]\n\n[pic]: attachments/photo.png#1.png\n"
        #expect(redirect(links, paths) == .rewritten("[b][pic]\n\n[pic]: attachments/copy.png#1.png\n"))
    }

    @Test func aSharedDefinitionWithTwoReadingsIsRefusedWhenOnlyOneOfThemIsRenamed() {
        let paths = ["attachments/photo.png#1.png", "attachments/photo.png"]
        let shared = "![a][pic] and [b][pic]\n\n[pic]: attachments/photo.png#1.png\n"
        func redirect(_ renames: [String]) -> AttachmentProtection.Redirect {
            let tree = AttachmentLinkDestinationTests().tree(with: paths)
            let moves = Dictionary(uniqueKeysWithValues: renames.map { ($0, "copy.png") })
            return AttachmentProtection.redirectedText(shared, of: "Note.md", tree: tree, renames: moves)
        }
        #expect(redirect(["attachments/photo.png"]) == .invalid)
        #expect(redirect(["attachments/photo.png#1.png"]) == .invalid)
        #expect(redirect(paths) == .invalid)
        #expect(redirect([]) == .unchanged)
    }

    /// A reference image whose label spans lines shows the file `#photo.png`, whichever way it names its definition.
    @Test(arguments: [
        "![multi\nline][pic]\n\n[pic]: #photo.png\n", "![multi\nline][]\n\n[multi line]: #photo.png\n",
        "![multi\nline]\n\n[multi line]: #photo.png\n",
    ])
    func aMultilineReferenceImageToAFileStartingWithAHashIsFound(_ markdown: String) {
        let tree = AttachmentLinkDestinationTests().tree(with: ["#photo.png"])
        let found = AttachmentProtection.attachments(
            in: markdown, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        #expect(found == ["#photo.png"])
    }

    /// A definition that an image and a link share is read as the image reads it: the file `#photo.png`.
    @Test func aSharedDefinitionToAFileStartingWithAHashIsFound() {
        let tree = AttachmentLinkDestinationTests().tree(with: ["#photo.png"])
        let markdown = "![a][pic] and [b][pic]\n\n[pic]: #photo.png\n"
        let found = AttachmentProtection.attachments(
            in: markdown, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        #expect(found == ["#photo.png"])
        let links = AttachmentProtection.fileLinks(in: markdown)
        #expect(links.contains { $0.isWholeDestination && $0.isMixedReference })
    }

    /// The preview reads a destination `//images/photo.png` as a path from the root of the vault (every empty
    /// segment of the path is dropped, `util.js` `resolveRelative`), not as a URL of another host: an image with the
    /// whole destination, a link with the part before its `#fragment`.
    @Test(arguments: [
        ("![](//images/photo.png)\n", "images/photo.png"), ("![](///images/photo.png)\n", "images/photo.png"),
        ("![](//vault/attachments/photo.png)\n", "vault/attachments/photo.png"),
        ("![](//images//photo%231.png)\n", "images/photo#1.png"),
        ("![](\n//images/photo.png)\n", "images/photo.png"),
        ("![multi\nline](//images/photo.png)\n", "images/photo.png"),
        ("[x](//images/photo.png)\n", "images/photo.png"), ("[x](//images/photo.png#page=2)\n", "images/photo.png"),
        ("[x](\n//images/photo.png)\n", "images/photo.png"),
        ("[x][d]\n\n[d]: //images/photo.png\n", "images/photo.png"),
        // Percent-encoded slashes: the model does not call it external, the preview decodes it to the same path.
        ("![](%2F%2Fimages/photo.png)\n", "images/photo.png"), ("[x](%2F%2Fimages/photo.png)\n", "images/photo.png"),
        ("![](%2F%2Fimages/a%23b.png)\n", "images/a#b.png"), ("![](%2F%2Fimages/a%2520b.png)\n", "images/a%20b.png"),
        ("[x](%2F%2Fimages/a%23b.png)\n", "images/a#b.png"), ("[x](//images/a%2520b.png#p)\n", "images/a%20b.png"),
    ])
    func aProtocolRelativeDestinationIsAPathInTheVault(_ markdown: String, _ path: String) {
        let tree = AttachmentLinkDestinationTests().tree(with: [path])
        let found = AttachmentProtection.attachments(
            in: markdown, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        #expect(found == [path])
    }

    /// In Markdown `//vault/…` is the folder `vault` of the vault, not the scheme of the preview: the only reading
    /// is the one of the renderer, so no copy is planned for `attachments/photo.png`.
    @Test(arguments: [
        "[x](//vault/attachments/photo.png)\n", "![](//vault/attachments/photo.png)\n",
        "[x][d]\n\n[d]: //vault/attachments/photo.png\n",
    ])
    func aProtocolRelativeVaultPathIsNotAVaultURL(_ markdown: String) {
        let tree = AttachmentLinkDestinationTests().tree(with: ["vault/attachments/photo.png", "attachments/photo.png"])
        let found = AttachmentProtection.attachments(
            in: markdown, of: "Note.md", index: NoteLinkIndex(root: tree), tree: tree)
        #expect(found == ["vault/attachments/photo.png"])
    }

    /// From a note in a folder, `//images/photo.png` is the file at the root of the vault, as the preview shows it,
    /// not the one next to the note.
    @Test(arguments: ["![](//images/photo.png)\n", "[x](//images/photo.png)\n"])
    func aProtocolRelativeDestinationStartsAtTheRoot(_ markdown: String) {
        let tree = AttachmentLinkDestinationTests().tree(with: ["images/photo.png", "Folder/images/photo.png"])
        let found = AttachmentProtection.attachments(
            in: markdown, of: "Folder/Secret.md", index: NoteLinkIndex(root: tree), tree: tree)
        #expect(found == ["images/photo.png"])
    }

    /// A definition at `//…#…` that an image and a link share names two files (the whole path and the part before
    /// the `#`): a copy of either one cannot rewrite it for both uses, so the lock is refused.
    @Test(arguments: ["images/photo.png", "images/photo.png#1.png"])
    func aSharedProtocolRelativeDefinitionIsNotRewrittenForOneUse(_ renamed: String) {
        let tree = AttachmentLinkDestinationTests().tree(with: ["images/photo.png", "images/photo.png#1.png"])
        let markdown = "![image][pic] [link][pic]\n\n[pic]: //images/photo.png#1.png\n"
        let links = AttachmentProtection.fileLinks(in: markdown)
        let mixed = Set(links.filter(\.isMixedReference).map(\.target))
        #expect(mixed.isSuperset(of: ["/images/photo.png", "/images/photo.png#1.png"]))
        let refused = AttachmentProtection.hasUnrewritableReference(
            links, of: "Note.md", index: NoteLinkIndex(root: tree), renames: [renamed: "copy"])
        #expect(refused)
    }

    /// Whether a URL is in a tag, in code or read already is asked of sorted bounds: the answers are those of a
    /// plain search through every range, also for ranges that overlap or nest.
    @Test func coveringRangesAnswerAsAPlainSearch() {
        let ranges = [10..<20, 0..<5, 12..<40, 15..<16, 50..<50, 60..<70]
        let covering = CoveringRanges(ranges)
        for lower in -2..<75 {
            for upper in lower..<(lower + 12) {
                let range = lower..<upper
                let plain = ranges.contains { $0.lowerBound <= lower && $0.upperBound >= upper }
                #expect(covering.covers(range) == plain, "\(range)")
            }
        }
        #expect(!CoveringRanges([]).covers(0..<1))
    }
}
