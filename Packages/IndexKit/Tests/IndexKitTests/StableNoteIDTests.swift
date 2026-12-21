import Foundation
import MarkdownKit
import Testing

@testable import IndexKit

/// The IDs the app writes (docs/02, "Stable note ID"): a random one for a note without an ID, never a change of an ID
/// the note has.
struct StableNoteIDTests {
    let id = UUID(uuidString: "3f2b8c1e-4d5a-4e6f-8a9b-0c1d2e3f4a5b")!

    @Test func anIDTheNoteHasIsKeptByteForByte() {
        for text in [
            "---\nid: meeting-notes\n---\nBody\n", "---\ntitle: A\nid: 42 # mine\n---\n",
            "---\nid: \(id.uuidString)\n---\n", "---\nid: [a, b]\n---\n",
        ] {
            #expect(StableNoteID.applying(UUID(), to: text) == text)
        }
    }

    @Test func aNoteWithoutAnIDGetsTheGivenOne() {
        let line = "id: 3f2b8c1e-4d5a-4e6f-8a9b-0c1d2e3f4a5b"
        #expect(StableNoteID.applying(id, to: "Body\n") == "---\n\(line)\n---\nBody\n")
        #expect(StableNoteID.applying(id, to: "---\nid:\ntitle: A\n---\n") == "---\n\(line)\ntitle: A\n---\n")
        #expect(StableNoteID.hasID(StableNoteID.applying(id, to: "Body\n")))
        #expect(!StableNoteID.hasID("---\nid: \"\"\n---\n"))
    }

    @Test func aNewNoteReplacesTheIDOfItsTemplate() {
        let template = "---\nid: template\ntags: [x]\n---\n# Day\n"
        #expect(
            StableNoteID.newNote(template, id: id) == "---\nid: \(id.uuidString.lowercased())\ntags: [x]\n---\n# Day\n")
        #expect(StableNoteID.newNote(template) != StableNoteID.newNote(template))
    }

    @Test func aRewriteKeepsTheOldIDOnlyWhenTheNewTextHasNone() {
        let old = "---\nid: Plan 7\n---\nOld\n"
        #expect(StableNoteID.keepingID(of: old, in: "New\n") == "---\nid: Plan 7\n---\nNew\n")
        #expect(StableNoteID.keepingID(of: old, in: "---\nid:\n---\nNew\n") == "---\nid: Plan 7\n---\nNew\n")
        #expect(StableNoteID.keepingID(of: old, in: "---\nid: other\n---\nNew\n") == "---\nid: other\n---\nNew\n")
        #expect(StableNoteID.keepingID(of: "Old\n", in: "New\n") == "New\n")
    }
}
