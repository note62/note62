import Foundation
import Testing

@testable import VaultKit

@Suite struct WebClipNoteTests {
    private let page = URL(string: "https://www.example.com/a/b?x=1")

    private func clip(
        title: String = "Fancy page", tags: [String] = [], selection: String? = nil
    ) -> ShareClip {
        ShareClip(
            url: "https://www.example.com/a/b?x=1", title: title, tags: tags, selection: selection,
            captured: Date(timeIntervalSince1970: 1_797_586_200))
    }

    // MARK: File name

    @Test func titleIsTheName() {
        #expect(WebClipNote.fileName(title: "Fancy page", url: page) == "Fancy page")
    }

    @Test func forbiddenCharactersBecomeSpacesAndWhitespaceCollapses() {
        #expect(WebClipNote.fileName(title: "a/b:c\\d\ne\t[f]#g", url: page) == "a b c d e f g")
        #expect(WebClipNote.fileName(title: "..hidden. ", url: page) == "hidden")
    }

    @Test func longTitleIsCutAtAWordBoundary() {
        let words = Array(repeating: "word", count: 40).joined(separator: " ")
        let name = WebClipNote.fileName(title: words, url: page)
        #expect(name.count <= WebClipNote.nameLimit)
        #expect(name.hasSuffix("word"))
        #expect(!name.hasSuffix(" "))
        #expect(name == Array(repeating: "word", count: 16).joined(separator: " "))
    }

    @Test func cutRightAfterAWordKeepsIt() {
        let title = String(repeating: "a", count: 79) + " tail"
        #expect(WebClipNote.fileName(title: title, url: page) == String(repeating: "a", count: 79))
    }

    @Test func oneLongWordIsCutHard() {
        let name = WebClipNote.fileName(title: String(repeating: "x", count: 200), url: page)
        #expect(name.count == WebClipNote.nameLimit)
    }

    @Test func trailingDotsAreDroppedAfterTheCut() {
        let title = String(repeating: "a", count: 79) + "...more"
        #expect(WebClipNote.fileName(title: title, url: page) == String(repeating: "a", count: 79))
    }

    @Test func emptyTitleGivesTheDomain() {
        #expect(WebClipNote.fileName(title: "  /: ", url: page) == "example.com")
        #expect(WebClipNote.fileName(title: "", url: URL(string: "https://news.example.org/x")) == "news.example.org")
        #expect(WebClipNote.fileName(title: "", url: nil) == "Web clip")
    }

    // MARK: Target

    @Test func folderIsWebClipsInTheFolderWithTheRole() {
        #expect(WebClipNote.folder(resources: "Zdroje") == "Zdroje/WebClips")
        #expect(WebClipNote.folder(resources: "Archiv/Zdroje") == "Archiv/Zdroje/WebClips")
        #expect(WebClipNote.folder(resources: nil) == "Resources/WebClips")
    }

    // MARK: Address

    @Test func onlyHttpLinksAreKept() {
        func address(_ text: String) -> URL? { WebClipNote.address(of: ShareClip(url: text, captured: .now)) }
        #expect(address(" https://example.com/x ")?.absoluteString == "https://example.com/x")
        #expect(address("HTTP://example.com") != nil)
        #expect(address("file:///etc/passwd") == nil)
        #expect(address("javascript:alert(1)") == nil)
        #expect(address("example.com") == nil)
        #expect(address("https://") == nil)
        #expect(address("") == nil)
    }

    // MARK: Text

    @Test func noteHasFrontmatterAndTheLink() throws {
        let url = try #require(page)
        #expect(
            WebClipNote.text(for: clip(), url: url) == """
                ---
                source_url: "https://www.example.com/a/b?x=1"
                captured: 2026-12-18T09:30:00Z
                type: source
                ---

                [Fancy page](https://www.example.com/a/b?x=1)

                """)
    }

    @Test func recordIdentityIsInTheFrontmatter() throws {
        let url = try #require(page)
        let text = WebClipNote.text(for: clip(), url: url, id: "ABC")
        #expect(text.hasPrefix("---\nshare_id: \"ABC\"\nsource_url:"))
        #expect(!WebClipNote.text(for: clip(), url: url).contains("share_id"))
    }

    @Test func tagsAreCleanedAndListed() throws {
        let url = try #require(page)
        let text = WebClipNote.text(for: clip(tags: ["#swift", " ", "my tag", "Swift", ""]), url: url)
        #expect(text.contains("tags: [\"swift\", \"my-tag\"]\n"))
    }

    @Test func selectionIsAQuoteUnderTheLink() throws {
        let url = try #require(page)
        let text = WebClipNote.text(for: clip(selection: "first\n\nthird\r\nfourth"), url: url)
        #expect(text.hasSuffix("(https://www.example.com/a/b?x=1)\n\n> first\n>\n> third\n> fourth\n"))
    }

    @Test func blankSelectionAddsNothing() throws {
        let url = try #require(page)
        #expect(!WebClipNote.text(for: clip(selection: " \n "), url: url).contains(">"))
    }

    @Test func titleWithBracketsAndAddressWithParenthesesStayALink() throws {
        let url = try #require(URL(string: "https://example.com/a_(b)"))
        let text = WebClipNote.text(for: clip(title: "A [b] c"), url: url)
        #expect(text.contains("[A \\[b\\] c](https://example.com/a_%28b%29)"))
    }

    @Test func emptyTitleShowsTheAddress() throws {
        let url = try #require(page)
        #expect(WebClipNote.text(for: clip(title: ""), url: url).contains("[https://www.example.com/a/b?x=1](https"))
    }

    @Test func frontmatterStringsAreEscaped() throws {
        let url = try #require(URL(string: "https://example.com/?q=%22x%22"))
        let text = WebClipNote.text(for: clip(tags: ["a\"b\\c"]), url: url)
        #expect(text.contains("tags: [\"a\\\"b\\\\c\"]"))
    }

    // MARK: Article

    @Test func theArticleComesAfterTheHeadingTheLinkTheCommentAndTheSelection() throws {
        var article = clip(selection: "Marked")
        article.comment = "Read later"
        article.article = "\n## Soil\r\n\nA deep bed.\n"
        let text = WebClipNote.text(for: article, url: try #require(page))
        #expect(
            text.hasSuffix(
                "---\n\n# Fancy page\n\n[example.com](https://www.example.com/a/b?x=1)\n\nRead later\n\n> Marked"
                    + "\n\n## Soil\n\nA deep bed.\n"))
    }

    @Test func anArticleWithoutATitleHasTheSiteAsItsHeading() throws {
        var article = clip(title: " \n")
        article.article = "Text"
        #expect(WebClipNote.text(for: article, url: try #require(page)).contains("\n# example.com\n\n[example.com]("))
    }

    @Test(arguments: [
        ("One\r\ntwo\u{2028}three\u{0}", "One two three"),
        ("![[Secret]] [a](b) <b>", "!\\[\\[Secret\\]\\] \\[a\\](b) \\<b>"),
        ("#tag C# `x` $1$ *a* _b_ ##", "\\#tag C\\# \\`x\\` \\$1\\$ \\*a\\* \\_b\\_ \\#\\#"),
        ("%%x%% ==y== ~~z~~ ^id &lt;", "\\%\\%x\\%\\% \\=\\=y\\=\\= \\~\\~z\\~\\~ \\^id \\&lt;"),
        ("https://e.example WWW.e.example a@e.example", "https\\://e.example WWW\\.e.example a\\@e.example"),
        ("Q & A: 100 % at 12:30, a = b!", "Q & A: 100 % at 12:30, a = b!"),
    ])
    func aTitleIsOnlyTextInTheHeading(title: String, heading: String) throws {
        var article = clip(title: title)
        article.article = "Text"
        #expect(WebClipNote.text(for: article, url: try #require(page)).contains("\n# \(heading)\n\n[example.com]("))
    }

    @Test func aRecordOfAnOlderBuildHasNoArticle() throws {
        let old = Data(#"{"url":"https://example.com/","title":"A","tags":[],"captured":"2026-12-18T09:30:00Z"}"#.utf8)
        #expect(try ShareClip.decoder().decode(ShareClip.self, from: old).article == nil)
    }

    @Test func linkOnlyLeavesTheArticleOut() {
        var draft = ShareClipDraft(url: "https://example.com/", article: "Text")
        #expect(draft.clip(captured: .now).article == "Text")
        draft.savesArticle = false
        #expect(draft.clip(captured: .now).article == nil)
    }
}
