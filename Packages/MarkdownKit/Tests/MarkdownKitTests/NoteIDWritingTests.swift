import Foundation
import Testing

@testable import MarkdownKit

private let id = UUID(uuidString: "3f2b8c1e-4d5a-4e6f-8a9b-0c1d2e3f4a5b")!
private let line = "note62-id: 3f2b8c1e-4d5a-4e6f-8a9b-0c1d2e3f4a5b"

@Test func settingIDWithoutFrontmatter() {
    #expect(NoteIdentity.settingID(id, in: "# Title\nBody\n") == "---\n\(line)\n---\n# Title\nBody\n")
    #expect(NoteIdentity.settingID(id, in: "") == "---\n\(line)\n---\n")
    #expect(NoteIdentity.settingID(id, in: "One\r\nTwo") == "---\r\n\(line)\r\n---\r\nOne\r\nTwo")
    #expect(NoteIdentity.settingID(id, in: "\u{FEFF}Body") == "\u{FEFF}---\n\(line)\n---\nBody")
}

@Test func settingIDInAFrontmatterWithoutIt() {
    #expect(
        NoteIdentity.settingID(id, in: "---\ntitle: A\ntags: [x]\n---\nBody")
            == "---\n\(line)\ntitle: A\ntags: [x]\n---\nBody")
    #expect(NoteIdentity.settingID(id, in: "---\n---\nBody") == "---\n\(line)\n---\nBody")
    #expect(
        NoteIdentity.settingID(id, in: "---\r\ntitle: A\r\n---\r\n") == "---\r\n\(line)\r\ntitle: A\r\n---\r\n")
    #expect(NoteIdentity.settingID(id, in: "---\n  title: A\n---\n") == "---\n  \(line)\n  title: A\n---\n")
}

@Test func settingIDRepairsAnInvalidOne() {
    #expect(NoteIdentity.settingID(id, in: "---\ntitle: A\nnote62-id: 42\n---\n") == "---\ntitle: A\n\(line)\n---\n")
    // A value on more lines goes with its key.
    #expect(
        NoteIdentity.settingID(id, in: "---\nnote62-id:\n  - a\n\n  - b\ntitle: A\n---\n")
            == "---\n\(line)\ntitle: A\n---\n")
    #expect(NoteIdentity.settingID(id, in: "---\nnote62-id:\n- a\ntitle: A\n---\n") == "---\n\(line)\ntitle: A\n---\n")
    // A repeated key: one line stays, where the first was.
    let repeated = "---\nnote62-id: \(UUID().uuidString)\ntitle: A\nnote62-id: x\n---\nBody"
    #expect(NoteIdentity.settingID(id, in: repeated) == "---\n\(line)\ntitle: A\n---\nBody")
}

@Test func settingIDReplacesAnotherID() {
    let other = "---\ntitle: A\nnote62-id: 00000000-0000-4000-8000-000000000000\n---\n"
    #expect(NoteIdentity.settingID(id, in: other) == "---\ntitle: A\n\(line)\n---\n")
    let flow = "---\n{title: A, note62-id: 00000000-0000-4000-8000-000000000000}\n---\n"
    #expect(NoteIdentity.settingID(id, in: flow) == "---\n{title: A, \(line)}\n---\n")
}

@Test func settingIDKeepsTheSameOne() {
    let text = "---\ntitle: A\n\(line.uppercased().replacingOccurrences(of: "NOTE62-ID", with: "note62-id"))\n---\n"
    #expect(NoteIdentity.settingID(id, in: text) == text)
}

@Test func settingIDLeavesWhatItCannotRead() {
    #expect(NoteIdentity.settingID(id, in: "---\ntitle: [A\n---\nBody") == nil)
    #expect(NoteIdentity.settingID(id, in: "---\n{title: A}\n---\nBody") == nil)
}
