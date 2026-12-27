import Foundation
import Testing

@testable import EditorKit

@Suite struct EditorTagTests {
    @Test func findsTheTagsOfTheTextAsTheIndexDoes() {
        let tags = EditorTags.tags(in: "work #area/sub and #čaj\n- [ ] ride #kolo")
        #expect(tags.map(\.name) == ["area/sub", "čaj", "kolo"])
        #expect(tags.first?.range == NSRange(location: 5, length: 9))
    }

    @Test(arguments: [
        "`#code`", "```\n#code\n```", "%% #comment %%", "https://example.com/#part", "# Heading",
        "color #ff00aa", "a#b", "[see #x](Note.md)", "[see #x](https://example.com)", "[[Note#Heading]]",
        "---\ntags: [kolo]\n---\ntext",
    ])
    func takesNothingElseForATag(text: String) {
        #expect(EditorTags.tags(in: text).isEmpty)
    }

    @Test func findsTheTagUnderACharacterAndUnderTheInsertionPoint() {
        let tags = EditorTags.tags(in: "a #one #two b")
        #expect(EditorTags.tag(under: 2, in: tags)?.name == "one")
        #expect(EditorTags.tag(under: 5, in: tags)?.name == "one")
        #expect(EditorTags.tag(under: 6, in: tags) == nil)
        #expect(EditorTags.tag(under: 7, in: tags)?.name == "two")
        // A click of the Mac gives the insertion point: the one behind the last character counts, as for a link.
        #expect(EditorTags.tag(atInsertionPoint: 6, in: tags)?.name == "one")
        #expect(EditorTags.tag(atInsertionPoint: 1, in: tags) == nil)
    }

    @MainActor @Test func aCommandClickOpensTheTag() {
        let session = EditorSession(text: "ride #kolo")
        var opened: [String] = []
        session.tagOpener = { opened.append($0) }
        #expect(session.openLink(at: 7, inNewTab: false))
        #expect(opened == ["kolo"])
        #expect(!session.openLink(at: 1, inNewTab: false))
        #expect(opened == ["kolo"])
    }

    @MainActor @Test func aTagDoesNothingWhereThereIsNothingToSearch() {
        let session = EditorSession(text: "ride #kolo")
        #expect(!session.openLink(at: 7, inNewTab: false))
        #expect(session.tag(under: 7) == nil)
    }

    @MainActor @Test func theTagsFollowTheText() {
        let session = EditorSession(text: "ride #kolo")
        session.tagOpener = { _ in }
        #expect(session.tag(under: 6)?.name == "kolo")
        session.applyTextChange(to: "ride #auto")
        #expect(session.tag(under: 6)?.name == "auto")
    }

    /// The same letters written with other code units: equal for Swift, but every offset after them moves.
    @MainActor @Test func theTagsFollowAChangeOfNormalization() {
        let session = EditorSession(text: "\u{E9} #kolo")
        session.tagOpener = { _ in }
        #expect(session.tag(under: 2)?.name == "kolo")
        session.applyTextChange(to: "e\u{301} #kolo")
        #expect(session.tag(under: 7)?.name == "kolo")
    }

    @MainActor @Test func aLinkWinsOverTheTag() {
        let session = EditorSession(text: "[[Note]] #kolo")
        var links: [String] = []
        var tags: [String] = []
        session.linkOpener = { link, _ in
            links.append(link.target)
            return true
        }
        session.tagOpener = { tags.append($0) }
        #expect(session.openLink(at: 3, inNewTab: false))
        #expect(session.openLink(at: 10, inNewTab: false))
        #expect(links == ["Note"])
        #expect(tags == ["kolo"])
    }
}
