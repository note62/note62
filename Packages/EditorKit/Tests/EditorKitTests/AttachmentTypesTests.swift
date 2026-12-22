import Foundation
import Testing

@testable import EditorKit

@Suite struct AttachmentTypesTests {
    private func takes(_ types: [String], name: Bool = false, text: Bool = false) -> Bool {
        AttachmentTypes.isAttachment(types, hasName: name, hasText: text)
    }

    @Test func imagesAndFilesAreAttachments() {
        #expect(takes(["public.png"]))
        #expect(takes(["public.heic", "public.jpeg"], name: true))
        #expect(takes(["com.adobe.pdf"], name: true))
        #expect(takes(["public.file-url"], text: true))
        // A text file that was dragged from the Files app is a file, a dragged piece of text is not.
        #expect(takes(["public.plain-text"], name: true))
        #expect(!takes(["public.utf8-plain-text"]))
    }

    @Test func textAndLinksStayText() {
        // A copied web page or table has both an image and text.
        #expect(!takes(["public.html", "public.utf8-plain-text"], text: true))
        #expect(!takes(["public.png"], text: true))
        #expect(!takes(["public.url"]))
        #expect(!takes(["public.url"], name: true))
        #expect(!takes(["com.apple.flat-rtfd"]))
    }
}
