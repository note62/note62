import Foundation
import Testing

@testable import EditorKit

@MainActor @Suite struct AttachmentEditTests {
    @Test func withoutProviderNothingIsAccepted() {
        let session = EditorSession(text: "a", clock: ManualClock())
        #expect(!session.acceptsAttachments)
        let edit = session.attachmentEdit(
            for: .image(Data([1]), fileExtension: "png"), replacing: NSRange(location: 0, length: 0))
        #expect(edit == nil)
    }

    @Test func insertsTheLinkAndPutsTheCaretAfterIt() throws {
        let session = EditorSession(text: "ab", clock: ManualClock())
        var seen: [EditorAttachment] = []
        session.attachmentProvider = {
            seen.append($0)
            return "![[x.png]]"
        }
        #expect(session.acceptsAttachments)
        let payload = EditorAttachment.image(Data([1, 2]), fileExtension: "png")
        let edit = try #require(session.attachmentEdit(for: payload, replacing: NSRange(location: 1, length: 0)))
        #expect(seen == [payload])
        #expect(edit.applying(to: "ab") == "a![[x.png]]b")
        #expect(edit.selection == NSRange(location: 11, length: 0))
    }

    @Test func aSelectionIsReplacedAndADeclinedPayloadChangesNothing() throws {
        let session = EditorSession(text: "abc", clock: ManualClock())
        session.attachmentProvider = { payload in
            if case .files(let urls) = payload {
                return urls.map { "[[\($0.lastPathComponent)]]" }.joined(separator: "\n")
            }
            return nil
        }
        let files = EditorAttachment.files([URL(fileURLWithPath: "/tmp/a.pdf"), URL(fileURLWithPath: "/tmp/b.pdf")])
        let edit = try #require(session.attachmentEdit(for: files, replacing: NSRange(location: 0, length: 3)))
        #expect(edit.applying(to: "abc") == "[[a.pdf]]\n[[b.pdf]]")
        #expect(
            session.attachmentEdit(
                for: .image(Data(), fileExtension: "png"), replacing: NSRange(location: 0, length: 0)) == nil)
    }
}
