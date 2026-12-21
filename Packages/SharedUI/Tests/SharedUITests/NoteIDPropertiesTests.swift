import Foundation
import Testing

@testable import SharedUI

/// The stable ID of a note (`id`, docs/02) belongs to the app: the Properties tab neither shows nor offers it,
/// and editing the other properties keeps its line byte for byte.
@Suite struct NoteIDPropertiesTests {
    private let idLine = "id: meeting-notes"

    @Test func theIDIsNotAProperty() {
        let text = "---\ntitle: Plan\n\(idLine)\n---\nBody\n"
        #expect(FrontmatterEditing.state(of: text).properties.map(\.key) == ["title"])
        // A frontmatter with the ID alone has no properties, but it is there: a new property goes into it.
        let alone = "---\n\(idLine)\n---\nBody\n"
        #expect(FrontmatterEditing.state(of: alone) == .properties([]))
        let added = FrontmatterEditing.setting(.text("Plan"), for: "title", in: alone)
        #expect(added?.hasPrefix("---\n") == true)
        #expect(added?.contains("\(idLine)\n") == true)
        #expect(added?.components(separatedBy: "---\n").count == 3)
    }

    @Test func theKeyCannotBeAddedByHand() {
        #expect(!FrontmatterEditing.isValidKey("id"))
        #expect(FrontmatterEditing.isValidKey("idea"))
        #expect(FrontmatterEditing.isValidKey("note62-id"))
    }

    @Test func editingOtherPropertiesKeepsTheID() throws {
        let text = "---\ntitle: Plan\n\(idLine)\ntags: [a]\n---\nBody\n"
        let changed = try #require(FrontmatterEditing.setting(.text("Other"), for: "title", in: text))
        #expect(changed == "---\ntitle: Other\n\(idLine)\ntags: [a]\n---\nBody\n")
        let removed = try #require(FrontmatterEditing.removing("tags", from: text))
        #expect(removed == "---\ntitle: Plan\n\(idLine)\n---\nBody\n")
        // Removing the last visible property leaves the frontmatter with the ID.
        let last = try #require(FrontmatterEditing.removing("title", from: "---\ntitle: Plan\n\(idLine)\n---\nBody\n"))
        #expect(last == "---\n\(idLine)\n---\nBody\n")
    }
}
