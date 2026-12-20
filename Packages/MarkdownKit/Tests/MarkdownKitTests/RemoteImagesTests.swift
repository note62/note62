import Foundation
import Testing

@testable import MarkdownKit

private func urls(_ text: String) -> [String] { RemoteImages.find(in: text).map(\.url) }

@Suite struct RemoteImagesTests {
    @Test func findsMarkdownImages() {
        let text =
            "![a](https://example.com/a.png) and ![](https://example.com/b.jpg \"title\") "
            + "and ![c](<https://e.com/c d.png>)\n"
        #expect(urls(text) == ["https://example.com/a.png", "https://example.com/b.jpg", "https://e.com/c d.png"])
    }

    @Test func findsHTMLImagesInAllAttributeForms() {
        let text = """
            <img src="https://e.com/a.png" alt="x">
            <IMG alt='y' SRC='https://e.com/b.png'/>
            <img src=https://e.com/c.png>
            <img src="https://e.com/d.png?x=1&amp;y=2">
            """
        #expect(
            urls(text) == [
                "https://e.com/a.png", "https://e.com/b.png", "https://e.com/c.png", "https://e.com/d.png?x=1&y=2",
            ])
    }

    @Test func findsAnImageThroughAReferenceDefinition() {
        let text = "![logo][l]\n\n[l]: https://example.com/logo.png\n"
        let found = RemoteImages.find(in: text)
        #expect(found.map(\.url) == ["https://example.com/logo.png"])
        #expect((text as NSString).substring(with: NSRange(found[0].range)) == "https://example.com/logo.png")
    }

    @Test func theDestinationIsTheOneThePreviewReads() {
        #expect(urls("![](https://e.com/i?a=1&amp;b=2)") == ["https://e.com/i?a=1&b=2"])
    }

    @Test func aDefinitionSharedWithALinkStillGivesTheImage() {
        let found = RemoteImages.find(in: "![t][pic] [original][pic]\n\n[pic]: https://e.com/p.png\n")
        #expect(found.map(\.url) == ["https://e.com/p.png"])
        #expect(found.map(\.isHTML) == [false])
    }

    @Test func plainHTTPIsNotOfferedBecauseThePreviewCannotShowIt() {
        #expect(urls("![](http://e.com/a.png) <img src=\"http://e.com/b.png\">") == [])
    }

    @Test func findsImagesWhoseDestinationLiesOnAnotherLine() {
        let text = "![photo](\nhttps://example.com/photo.png\n)\n\n![b](\n<https://e.com/b.png?x=1&amp;y=2> \"t\"\n)\n"
        let found = RemoteImages.find(in: text)
        #expect(found.map(\.url) == ["https://example.com/photo.png", "https://e.com/b.png?x=1&y=2"])
        let ns = text as NSString
        #expect(ns.substring(with: NSRange(found[0].range)) == "https://example.com/photo.png")
        #expect(found.allSatisfy { !$0.isHTML })
    }

    @Test func aMultilineImageInACodeBlockOrAPlainLinkIsNotOffered() {
        let text = "```\n![a](\nhttps://e.com/a.png\n)\n```\n\n[link](\nhttps://e.com/b.png\n)\n"
        #expect(urls(text) == [])
    }

    @Test func ignoresWhatThePreviewDoesNotShow() {
        let text = """
            [link](https://e.com/a.png)
            ![local](attachments/a.png)
            ![[b.png]]
            ![ftp](ftp://e.com/c.png)
            ![proto](//e.com/d.png)
            <img src="attachments/e.png">
            `![code](https://e.com/f.png)`
            ```
            ![fence](https://e.com/g.png)
            <img src="https://e.com/h.png">
            ```

                ![indented](https://e.com/i.png)

            <!-- <img src="https://e.com/j.png"> -->
            """
        #expect(urls(text) == [])
    }

    @Test func rangesAreUTF16OffsetsOfTheTextEvenAfterWideCharacters() {
        let text = "😀 ![a](https://e.com/a.png) 😀 <img src=\"https://e.com/b.png\">"
        let found = RemoteImages.find(in: text)
        #expect(found.count == 2)
        for item in found { #expect((text as NSString).substring(with: NSRange(item.range)) == item.url) }
    }

    @Test func rewritingKeepsTheRestByteForByte() {
        let text = "Intro\r\n😀 ![a](https://e.com/a.png \"t\")\r\n<img src='https://e.com/b.png' width=3>\r\n\tend"
        let found = RemoteImages.find(in: text)
        let result = RemoteImages.rewriting(
            text,
            [
                (found[0].range, "attachments/a-1.png"),
                (found[1].range, "attachments/b-1.webp"),
            ])
        #expect(
            result
                == "Intro\r\n😀 ![a](attachments/a-1.png \"t\")\r\n<img src='attachments/b-1.webp' width=3>\r\n\tend")
    }

    @Test func rewritingWithoutReplacementsIsTheIdentity() {
        let text = "![a](https://e.com/a.png)"
        #expect(RemoteImages.rewriting(text, []) == text)
    }

    @Test func aNoteWithoutHTTPIsQuicklyRuledOut() {
        #expect(!RemoteImages.mayContain("# Title\n![a](attachments/a.png)"))
        #expect(RemoteImages.mayContain("![a](HTTPS://e.com/a.png)"))
    }
}
