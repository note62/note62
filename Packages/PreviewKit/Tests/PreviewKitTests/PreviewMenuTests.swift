import Foundation
import Testing

@testable import PreviewKit

/// What the context menu of the preview offers for a spot of the page, and how the bridge reads the description.
@Suite(.timeLimit(.minutes(3))) struct PreviewMenuTests {
    private let task = PreviewMenuContext.Task(state: .progress, target: .line(4))
    private let web = PreviewMenuLink.web(URL(string: "https://example.com/a")!)

    @Test func plainTextOffersOnlyEditNote() {
        #expect(PreviewMenu.items(for: PreviewMenuContext()) == [.editNote])
    }

    @Test func aTaskOffersEveryStateAndChecksTheCurrentOne() {
        let items = PreviewMenu.items(for: PreviewMenuContext(task: task))
        #expect(
            items == [
                .taskState(.open, isCurrent: false), .taskState(.progress, isCurrent: true),
                .taskState(.done, isCurrent: false), .taskState(.cancelled, isCurrent: false),
                .separator, .editNote,
            ])
    }

    @Test func aLinkOffersOpenAndCopy() {
        #expect(PreviewMenu.items(for: PreviewMenuContext(link: web)) == [.openLink, .copyLink, .separator, .editNote])
    }

    @Test func anImageAndASelectionOfferCopy() {
        let image = URL(string: "note62://vault/a.png")!
        #expect(PreviewMenu.items(for: PreviewMenuContext(image: image)) == [.copyImage, .separator, .editNote])
        #expect(
            PreviewMenu.items(for: PreviewMenuContext(hasSelection: true)) == [.copySelection, .separator, .editNote])
        #expect(
            PreviewMenu.items(for: PreviewMenuContext(image: image, hasSelection: true))
                == [.copyImage, .copySelection, .separator, .editNote])
    }

    @Test func everythingTogetherIsSeparatedIntoGroupsWithoutDoubleSeparators() {
        let context = PreviewMenuContext(
            task: task, link: web, image: URL(string: "https://e.com/i.png"), hasSelection: true)
        let items = PreviewMenu.items(for: context)
        #expect(items.count == 12)  // 4 states, 2 for the link, 2 copies, "Edit Note" and 3 separators
        #expect(items.first != .separator && items.last == .editNote)
        for (before, after) in zip(items, items.dropFirst()) { #expect(!(before == .separator && after == .separator)) }
        #expect(items.filter { $0 == .separator }.count == 3)
    }

    @Test func copyLinkGivesTheAddressOrTheWikiLink() {
        #expect(web.copyText == "https://example.com/a")
        #expect(PreviewMenuLink.note(path: "A.md", target: "A", fragment: "", atLine: nil).copyText == "[[A]]")
        #expect(PreviewMenuLink.note(path: nil, target: "A", fragment: "Sekce", atLine: nil).copyText == "[[A#Sekce]]")
    }

    // MARK: the message of the page

    private func parse(_ body: [String: Any]) -> (PreviewMenuContext, DocumentStamp)? {
        var body = body
        body["type"] = "contextMenu"
        body["rev"] = 3
        body["note"] = "N.md"
        if case .contextMenu(let context, let stamp)? = BridgeMessage.parse(body, isMainFrame: true) {
            return (context, stamp)
        }
        return nil
    }

    @Test func aTaskMessageIsReadWithItsStamp() throws {
        let parsed = try #require(parse(["selection": false, "line": 4, "task": ["state": "done", "line": 4]]))
        #expect(parsed.0.task == .init(state: .done, target: .line(4)))
        #expect(parsed.0.line == 4)
        #expect(parsed.1 == DocumentStamp(revision: 3, note: "N.md"))
    }

    @Test func aTaskOfAViewCarriesItsNoteAndSource() throws {
        let task: [String: Any] = ["state": "open", "path": "A/B.md", "line": 7, "source": "- [ ] x"]
        let parsed = try #require(parse(["selection": true, "task": task]))
        #expect(parsed.0.task == .init(state: .open, target: .viewTask(path: "A/B.md", line: 7, source: "- [ ] x")))
        #expect(parsed.0.hasSelection)
        #expect(parse(["selection": false, "task": ["state": "open", "path": "../x.md", "line": 1]])?.0.task == nil)
    }

    @Test func forgedPartsAreDroppedAndTheRestKept() throws {
        let forged = try #require(
            parse([
                "selection": false, "line": -1, "task": ["state": "evil", "line": 1],
                "link": ["url": "file:///etc/passwd"],
                "image": "file:///etc/passwd",
            ]))
        #expect(forged.0 == PreviewMenuContext())
        #expect(parse(["line": 1]) == nil)  // no `selection`
        #expect(parse(["selection": false, "task": ["state": "done", "line": 2.5]])?.0.task == nil)
    }

    @Test func linksAndImagesAreChecked() throws {
        let context = try #require(
            parse(["selection": false, "link": ["url": "https://example.com/x"], "image": "note62://vault/a%20b.png"]))
        #expect(context.0.link == .web(URL(string: "https://example.com/x")!))
        #expect(context.0.image == URL(string: "note62://vault/a%20b.png"))
        let note = try #require(
            parse(["selection": false, "link": ["target": "A", "path": "A.md", "fragment": "S", "atLine": 3]]))
        #expect(note.0.link == .note(path: "A.md", target: "A", fragment: "S", atLine: 3))
        #expect(
            parse(["selection": false, "link": ["target": "A", "path": "/abs.md", "fragment": ""]])?.0.link == nil)
        #expect(BridgeMessage.imageURL("note62://app/preview.js") == nil)
        #expect(BridgeMessage.imageURL("javascript:alert(1)") == nil)
        #expect(BridgeMessage.imageURL("data:image/png;base64,AAAA") == nil)
    }

    @Test func aSubframeCannotAskForTheMenu() {
        let body: [String: Any] = ["type": "contextMenu", "selection": false, "rev": 1, "note": "a.md"]
        #expect(BridgeMessage.parse(body, isMainFrame: false) == nil)
    }
}
