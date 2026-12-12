import Foundation
import Testing
import VaultKit

@testable import MCPKit

/// A note as another Markdown editor may have written it (the same content in every variant), so a test can say exactly
/// which bytes the write tools of MCP may change (issue 182).
struct NoteFixture: Sendable, CustomTestStringConvertible {
    let name: String
    let bom: Bool
    let eol: @Sendable (Int) -> String
    /// Text after the last line: a newline, nothing, or blank lines.
    let tail: @Sendable (String) -> String

    var testDescription: String { name }

    static let lines = [
        "---", "title: Plan", "tags: [b, a]", "zeta: 1", "# a comment inside the frontmatter", "alpha:   2", "---",
        "# Heading", "", "- [ ] Call @2026-12-24 #home", "- [ ] Second task", "See [[Servis kola]] and [md](Uvod.md)",
        "Last line",
    ]

    /// 1-based line of the task `Call`.
    static let taskLine = 10

    static let all: [NoteFixture] = [
        NoteFixture(name: "LF", bom: false, eol: { _ in "\n" }, tail: { $0 }),
        NoteFixture(name: "CRLF", bom: false, eol: { _ in "\r\n" }, tail: { $0 }),
        NoteFixture(name: "BOM and LF", bom: true, eol: { _ in "\n" }, tail: { $0 }),
        NoteFixture(name: "BOM and CRLF", bom: true, eol: { _ in "\r\n" }, tail: { $0 }),
        NoteFixture(name: "no newline at the end", bom: false, eol: { _ in "\n" }, tail: { _ in "" }),
        NoteFixture(name: "blank lines at the end", bom: false, eol: { _ in "\n" }, tail: { $0 + "\n\n" }),
        NoteFixture(name: "mixed endings", bom: false, eol: { $0 % 2 == 0 ? "\r\n" : "\n" }, tail: { $0 }),
    ]

    var bytes: Data {
        var text = bom ? "\u{FEFF}" : ""
        for (index, line) in Self.lines.enumerated() {
            text += line
            text += index < Self.lines.count - 1 ? eol(index) : tail(eol(index))
        }
        return Data(text.utf8)
    }
}

private func replacingOnce(_ data: Data, _ old: String, with new: String) -> Data {
    let needle = Data(old.utf8)
    guard let range = data.range(of: needle), data.range(of: needle, in: range.upperBound..<data.endIndex) == nil
    else {
        Issue.record("\"\(old)\" is not in the fixture exactly once")
        return data
    }
    var result = data
    result.replaceSubrange(range, with: Data(new.utf8))
    return result
}

/// Compares the bytes of a file and, when they differ, shows both with the line endings visible.
private func expectBytes(
    _ env: WriteEnv, _ path: String, _ expected: Data, sourceLocation: SourceLocation = #_sourceLocation
) throws {
    let actual = try Data(contentsOf: env.root.appendingPathComponent(path))
    let show = { (data: Data) in (String(bytes: data, encoding: .utf8) ?? "?").debugDescription }
    #expect(actual == expected, "actual \(show(actual)), expected \(show(expected))", sourceLocation: sourceLocation)
}

/// The write tools of MCP change the bytes they were asked to change and keep the rest: line endings, a BOM, the end of
/// the file, the order and the formatting of the frontmatter (docs/08, docs/13).
@Suite("Write tools: bytes of the notes")
struct MCPByteFidelityTests {
    private func environment(_ fixture: NoteFixture) async throws -> WriteEnv {
        try await WriteEnv(prepare: { root in
            try fixture.bytes.write(to: root.appendingPathComponent("Note.md"))
        })
    }

    @Test(arguments: NoteFixture.all)
    func completingATaskChangesOnlyItsLine(_ fixture: NoteFixture) async throws {
        let env = try await environment(fixture)
        let result = await env.call(
            "update_task",
            ["path": "Note.md", "line": .int(NoteFixture.taskLine), "expected_text": "Call", "state": "done"])
        #expect(!result.isError, "\(result.text)")
        let expected = replacingOnce(
            fixture.bytes, "- [ ] Call @2026-12-24 #home", with: "- [x] Call @2026-12-24 #home done:2026-12-10")
        try expectBytes(env, "Note.md", expected)
        // What the history keeps is the note as it was, byte for byte.
        #expect(env.history.versions.first?.data == fixture.bytes)
    }

    @Test(arguments: NoteFixture.all)
    func movingANoteRewritesOnlyTheLinksToIt(_ fixture: NoteFixture) async throws {
        let env = try await environment(fixture)
        let result = await env.call(
            "move_note", ["from": "Projects/Kolo/Servis kola.md", "to": "Projects/Kolo/Servis kola 2027.md"])
        #expect(!result.isError, "\(result.text)")
        // The link to another note stays as it was.
        let expected = replacingOnce(fixture.bytes, "[[Servis kola]]", with: "[[Servis kola 2027]]")
        try expectBytes(env, "Note.md", expected)
    }

    @Test(arguments: NoteFixture.all)
    func addingATaskKeepsEverythingBeforeIt(_ fixture: NoteFixture) async throws {
        let env = try await environment(fixture)
        let result = await env.call("add_task", ["text": "New task", "path": "Note.md"])
        #expect(!result.isError, "\(result.text)")
        let after = try Data(contentsOf: env.root.appendingPathComponent("Note.md"))
        // The note is the same bytes (a BOM, CRLF, the frontmatter); only the end grows.
        #expect(after.starts(with: fixture.bytes), "the beginning of the note changed")
        let appended = String(bytes: after.dropFirst(fixture.bytes.count), encoding: .utf8) ?? ""
        #expect(appended.contains("- [ ] New task"))
    }
}
