import Foundation
import Testing

@testable import MarkdownKit

private let id = "3f2b8c1e-4d5a-4e6f-8a9b-0c1d2e3f4a5b"
private let line = "id: 3f2b8c1e-4d5a-4e6f-8a9b-0c1d2e3f4a5b"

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

@Test func settingIDFillsAnEmptyKey() {
    for empty in ["id:", "id: \"\"", "id: null", "'id': ''"] {
        #expect(NoteIdentity.settingID(id, in: "---\ntitle: A\n\(empty)\n---\n") == "---\ntitle: A\n\(line)\n---\n")
    }
    // In a flow mapping the key cannot be filled in its line: left as it is.
    #expect(NoteIdentity.settingID(id, in: "---\n{title: A, id: \"\"}\n---\n") == nil)
}

@Test func settingIDKeepsAnyIDTheNoteHas() {
    for text in [
        "---\ntitle: A\nid: 42\n---\n",
        "---\nid: meeting-notes # mine\n---\nBody",
        "---\nid: 00000000-0000-4000-8000-000000000000\n---\n",
        "---\n{title: A, id: x}\n---\n",
    ] {
        #expect(NoteIdentity.settingID(id, in: text) == text, "\(text)")
    }
}

@Test func settingIDNeverTouchesAValueItCannotRead() {
    for text in [
        "---\nid:\n  - a\n  - b\ntitle: A\n---\n",
        "---\nid: [a]\n---\n",
        "---\nid: x\ntitle: A\nid: y\n---\nBody",
        "---\ntitle: [A\n---\nBody",
    ] {
        #expect(NoteIdentity.settingID(id, in: text) == nil, "\(text)")
        #expect(NoteIdentity.settingID(id, in: text, replacing: true) == nil, "\(text)")
    }
    #expect(NoteIdentity.settingID(id, in: "---\n{title: A}\n---\nBody") == nil)
}

@Test func settingIDReplacingAnotherOne() {
    let other = "---\ntitle: A\nid: template-note # from the template\n---\n"
    #expect(NoteIdentity.settingID(id, in: other, replacing: true) == "---\ntitle: A\n\(line)\n---\n")
    let flow = "---\n{title: A, id: 00000000-0000-4000-8000-000000000000}\n---\n"
    #expect(NoteIdentity.settingID(id, in: flow, replacing: true) == "---\n{title: A, \(line)}\n---\n")
    // The value of the key is replaced, not the same text of another property.
    let same = "---\n{title: meeting, id: meeting}\n---\n"
    #expect(NoteIdentity.settingID(id, in: same, replacing: true) == "---\n{title: meeting, \(line)}\n---\n")
    let lines = "---\n{\nid: 007, title: A\n}\n---\n"
    #expect(NoteIdentity.settingID(id, in: lines, replacing: true) == "---\n{\n\(line), title: A\n}\n---\n")
    let nested = "---\n{title: {a: 1,\n  b: 2}, id: meeting}\n---\n"
    #expect(NoteIdentity.settingID(id, in: nested, replacing: true) == "---\n{title: {a: 1,\n  b: 2}, \(line)}\n---\n")
    let json = "---\n{\"id\":\"meeting\"}\n---\n"
    #expect(NoteIdentity.settingID(id, in: json, replacing: true) == "---\n{\"id\":\(id)}\n---\n")
    let number = "---\n{id: 007, title: A}\n---\n"
    #expect(NoteIdentity.settingID(id, in: number, replacing: true) == "---\n{\(line), title: A}\n---\n")
}

@Test func settingIDPastACommentInAFlowMapping() {
    // A comment in the mapping is no structure: the ID after it is replaced, the rest stays as it is (#1079).
    let comment = "---\n{title: A, # }\n id: meeting}\n---\nBody\n"
    #expect(NoteIdentity.settingID(id, in: comment, replacing: true) == "---\n{title: A, # }\n \(line)}\n---\nBody\n")
    let after = "---\n{id: meeting # the template\n}\n---\n"
    #expect(NoteIdentity.settingID(id, in: after, replacing: true) == "---\n{\(line) # the template\n}\n---\n")
    let plain = "---\n{title: a#b, id: meeting}\n---\n"
    #expect(NoteIdentity.settingID(id, in: plain, replacing: true) == "---\n{title: a#b, \(line)}\n---\n")
}

@Test func settingIDQuotesWhatYAMLWouldReadOtherwise() {
    #expect(NoteIdentity.settingID("null", in: "Body") == "---\nid: \"null\"\n---\nBody")
    #expect(NoteIdentity.settingID("a: \"b\"", in: "Body") == "---\nid: \"a: \\\"b\\\"\"\n---\nBody")
    #expect(NoteIdentity.state(in: NoteIdentity.settingID("a: \"b\"", in: "Body") ?? "") == .valid("a: \"b\""))
}
