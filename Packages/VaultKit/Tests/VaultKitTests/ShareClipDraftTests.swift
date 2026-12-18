import Foundation
import Testing

@testable import VaultKit

@Suite struct ShareClipDraftTests {
    private let date = Date(timeIntervalSince1970: 1_797_586_200)

    @Test func tagsAreSplitAtSpacesAndCommas() {
        let draft = ShareClipDraft(url: "https://example.com", tagsText: " #a, b  c,,\td ")
        #expect(draft.tags == ["#a", "b", "c", "d"])
    }

    @Test func emptyTagsFieldHasNoTags() {
        #expect(ShareClipDraft(url: "https://example.com", tagsText: "  ,  ").tags.isEmpty)
    }

    @Test func clipKeepsTheAddressAndTrimsTheTitle() {
        let clip = ShareClipDraft(url: "https://example.com/a?b=1", title: "  Title ěš \n").clip(captured: date)
        #expect(clip == ShareClip(url: "https://example.com/a?b=1", title: "Title ěš", captured: date))
    }

    @Test func blankSelectionIsDropped() {
        #expect(ShareClipDraft(url: "u", selection: " \n ").clip(captured: date).selection == nil)
        #expect(ShareClipDraft(url: "u", selection: nil).clip(captured: date).selection == nil)
    }

    @Test func selectionIsKeptAsSent() {
        #expect(ShareClipDraft(url: "u", selection: " quote \n").clip(captured: date).selection == " quote \n")
    }

    @Test func clipRoundTripsThroughTheMailbox() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "n62-draft-" + UUID().uuidString)
        let box = ShareClipMailbox(directory: root.appending(path: "ShareClips"))
        let clip = ShareClipDraft(url: "https://example.com", title: "T", tagsText: "x y").clip(captured: date)
        let entry = try box.submit(clip)
        #expect(try box.read(entry) == clip)
    }
}
