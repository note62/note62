import Foundation
import Testing

@testable import VaultKit

/// What the Share extension makes of the texts an app sends with an address (docs/10).
@Suite struct SharedReadingTests {
    private let page = URL(string: "https://example.com/garden/tomatoes")!

    /// Safari and the standard share sheet leave the item title empty and send the page title as the content text
    /// (#1558).
    @Test func contentTextNextToAnAddressIsTheTitle() {
        let read = SharedReading(url: page, pieces: [.content("How to grow tomatoes")])
        #expect(read.title == "How to grow tomatoes")
        #expect(read.selection == nil)
        #expect(read.text == nil)
    }

    @Test func itemTitleWinsAndTheContentTextStaysSelected() {
        let read = SharedReading(url: page, pieces: [.title("Tomatoes"), .content("Water them in the morning")])
        #expect(read.title == "Tomatoes")
        #expect(read.selection == "Water them in the morning")
    }

    @Test func aTextOfSeveralLinesIsSelectedNotATitle() {
        let read = SharedReading(url: page, pieces: [.content("First line\nSecond line")])
        #expect(read.title.isEmpty)
        #expect(read.selection == "First line\nSecond line")
    }

    @Test func aVeryLongTextIsSelectedNotATitle() {
        let long = String(repeating: "tomato ", count: 60)
        let read = SharedReading(url: page, pieces: [.content(long)])
        #expect(read.title.isEmpty)
        #expect(read.selection == long.trimmingCharacters(in: .whitespaces))
    }

    @Test func aTextAttachmentIsSelectedNotATitle() {
        let read = SharedReading(url: page, pieces: [.attachment("Water them in the morning")])
        #expect(read.title.isEmpty)
        #expect(read.selection == "Water them in the morning")
    }

    @Test func theAddressSentAsContentTextIsNeither() {
        let read = SharedReading(url: page, pieces: [.content(page.absoluteString)])
        #expect(read.title.isEmpty)
        #expect(read.selection == nil)
    }

    @Test func aTextThatIsOneAddressGivesTheAddress() {
        let read = SharedReading(url: nil, pieces: [.attachment("https://example.com/garden/tomatoes")])
        #expect(read.url == page)
        #expect(read.selection == nil)
        #expect(read.text == nil)
    }

    @Test func textsWithoutAnAddressAreTheTextEachOnce() {
        let read = SharedReading(
            url: nil, pieces: [.content("Buy seeds"), .attachment("Buy seeds"), .attachment("Soil")])
        #expect(read.url == nil)
        #expect(read.title.isEmpty)
        #expect(read.text == "Buy seeds\n\nSoil")
    }

    @Test func emptyPiecesAreLeftOut() {
        let read = SharedReading(url: page, pieces: [.title("  "), .content(" \n "), .attachment("")])
        #expect(read.title.isEmpty)
        #expect(read.selection == nil)
    }
}
