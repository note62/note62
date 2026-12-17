import Foundation
import Testing

@testable import SharedUI

@Suite("Clipboard paste decision")
struct ClipboardPasteDecisionTests {
    private let shot = URL(fileURLWithPath: "/tmp/screenshots/Shot 1.png")
    private let second = URL(fileURLWithPath: "/tmp/screenshots/Shot 2.png")
    private let picture = Data([1, 2, 3])

    @Test func fileWithPathAsTextAttachesTheFileNotThePath() {
        let contents = ClipboardContents(fileURLs: [shot], text: shot.path, imageData: picture)
        #expect(ClipboardPasteDecision.decide(contents) == .attachFiles([shot]))
    }

    @Test func severalFilesAreAllAttached() {
        let contents = ClipboardContents(fileURLs: [shot, second], text: "Shot 1.png\nShot 2.png")
        #expect(ClipboardPasteDecision.decide(contents) == .attachFiles([shot, second]))
    }

    @Test func nonFileURLsAreNotFiles() {
        let web = URL(string: "https://example.com/a.png")!
        #expect(ClipboardPasteDecision.decide(ClipboardContents(fileURLs: [web], text: "x")) == .pasteText("x"))
    }

    @Test func imageDataOnlyIsAnImageAttachment() {
        let contents = ClipboardContents(imageData: picture)
        #expect(ClipboardPasteDecision.decide(contents) == .attachImageData(picture))
    }

    @Test func textOnlyIsPastedAsText() {
        #expect(ClipboardPasteDecision.decide(ClipboardContents(text: "hello")) == .pasteText("hello"))
    }

    @Test func textWithAPictureOfItPastesTheText() {
        let contents = ClipboardContents(text: "a\tb", imageData: picture)
        #expect(ClipboardPasteDecision.decide(contents) == .pasteText("a\tb"))
    }

    @Test func unreadableImageTypeIsReported() {
        let contents = ClipboardContents(hasImageType: true)
        #expect(ClipboardPasteDecision.decide(contents) == .reportUnreadableImage)
    }

    @Test func unsupportedTypesAndAnEmptyClipboardDoNothing() {
        #expect(ClipboardPasteDecision.decide(ClipboardContents()) == .nothing)
        #expect(ClipboardPasteDecision.decide(ClipboardContents(text: "")) == .nothing)
    }
}
