import Foundation
import Testing

@testable import EditorKit

@Suite struct LinkTapTests {
    @Test(arguments: [
        (false, true, false, true),
        (true, true, false, false),
        (true, true, true, true),
        (true, false, false, true),
        (false, false, false, true),
    ])
    func opensOnlyWhenNotWritingOrWithCommand(isWriting: Bool, isEditable: Bool, command: Bool, opens: Bool) {
        #expect(LinkTap.opens(isWriting: isWriting, isEditable: isEditable, command: command) == opens)
    }

    @Test func findsTheLinkUnderTheCharacter() {
        let links = EditorLinks.links(in: "a [[One]][[Two]] b")
        #expect(LinkTap.link(at: 2, in: links)?.target == "One")
        #expect(LinkTap.link(at: 8, in: links)?.target == "One")
        #expect(LinkTap.link(at: 9, in: links)?.target == "Two")
        #expect(LinkTap.link(at: 0, in: links) == nil)
        #expect(LinkTap.link(at: 16, in: links) == nil)
    }

    @Test(arguments: ["`[[One]]`", "```\n[[One]]\n```", "%% [[One]] %%", "[web](https://example.com)"])
    func hasNoLinkInCodeCommentsAndAddresses(text: String) {
        #expect(EditorLinks.links(in: text).isEmpty)
    }
}
