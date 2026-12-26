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

    @Test func textCommentAndPlaceAreKept() {
        let vault = UUID()
        let clip = ShareClipDraft(
            title: "T", text: "body\n", comment: " why ", place: .folder("A/B"), vault: vault
        ).clip(captured: date)
        #expect(clip.content == .text("body\n"))
        #expect(clip.comment == "why")
        #expect(clip.place == .folder("A/B"))
        #expect(clip.vault == vault)
        #expect(ShareClipDraft(text: " ", place: .inbox, vault: vault).clip(captured: date).vault == nil)
        #expect(ShareClipDraft(text: " \n").clip(captured: date).content == nil)
    }

    @Test func recordOfAnOlderBuildIsStillRead() throws {
        let old = #"{"captured":"2026-12-18T09:30:00Z","tags":["a"],"title":"T","url":"https://example.com"}"#
        let clip = try ShareClip.decoder().decode(ShareClip.self, from: Data(old.utf8))
        #expect(clip.content == .link(URL(string: "https://example.com")!))
        #expect(clip.place == nil && clip.text == nil && clip.files == nil)
    }

    @Test func placesRoundTripAndAnUnknownOneIsNotARecord() throws {
        for place in [ShareClipPlace.inbox, .webClips, .folder("A b/č")] {
            let data = try ShareClip.encoder().encode(ShareClip(place: place, captured: date))
            #expect(try ShareClip.decoder().decode(ShareClip.self, from: data).place == place)
        }
        let bad = #"{"captured":"2026-12-18T09:30:00Z","place":"moon","tags":[],"title":"","url":""}"#
        do {
            _ = try ShareClip.decoder().decode(ShareClip.self, from: Data(bad.utf8))
            Issue.record("An unknown place was read")
        } catch is DecodingError {
        }
    }

    @Test func listOfPlacesOfTheBuildBeforeFilesIsStillRead() throws {
        let data = Data(#"{"vault":"00000000-0000-0000-0000-000000000001","folders":["Work"]}"#.utf8)
        let places = try JSONDecoder().decode(SharePlaces.self, from: data)
        #expect(places.folders == ["Work"] && !places.inboxIsLocked && !places.webClipsIsLocked)
    }

    @Test func listOfPlacesHasNoLockedFolder() {
        let vault = UUID()
        let list = SharePlaces.list(
            vault: vault, folders: ["Inbox", "A", "A/B", "AB", "Work", "Work/Secret"],
            locked: ["A", "Work/Secret"], inbox: "Inbox", webClips: "A/Clips")
        #expect(list.folders == ["AB", "Work"])
        #expect(!list.inboxIsLocked && list.webClipsIsLocked)
        #expect(!list.takesFiles(.webClips) && list.takesFiles(.inbox) && list.takesFiles(.folder("AB")))
    }

    @Test func missingContainerSaysWhatIsMissing() {
        #expect(SharedContainer.url(group: "") == .failure(.identifier))
        #expect(SharedContainer.url(group: nil) == .failure(.identifier))
    }

    @Test func clipRoundTripsThroughTheMailbox() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "n62-draft-" + UUID().uuidString)
        let box = ShareClipMailbox(directory: root.appending(path: "ShareClips"))
        let clip = ShareClipDraft(url: "https://example.com", title: "T", tagsText: "x y").clip(captured: date)
        let entry = try box.submit(clip)
        #expect(try box.read(entry) == clip)
    }
}
