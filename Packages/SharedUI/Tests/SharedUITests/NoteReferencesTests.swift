import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct NoteReferencesTests {
    private func session(_ folder: TempFolder) async throws -> VaultSession {
        try folder.write("Inbox.md", "# Inbox\n")
        try folder.write("Garden.md", "# Garden\n\n## Plan\n\nPlant it. ^plant\n")
        try folder.write("A/Todo.md", "# Todo A\n")
        try folder.write("B/Todo.md", "# Todo B\n")
        try folder.writeBytes("attachments/pic.png", [1, 2, 3])
        try folder.writeBytes("attachments/doc.pdf", [1, 2, 3])
        try folder.writeBytes("attachments/data.zip", [1, 2, 3])
        try folder.write("flow.mmd", "graph TD\n")
        return try await makeIndexedSession(folder)
    }

    private func references(_ text: String, in session: VaultSession) -> NoteReferences {
        session.noteReferences(forText: text, note: "Inbox.md")
    }

    @Test func splitsNotesWebAndFiles() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let text = """
            # Inbox
            [[Garden]] and [site](https://www.example.com/a?b=1) and ![[pic.png]]
            ![[doc.pdf]] [[data.zip]] [mail](mailto:me@example.com)
            """
        let found = references(text, in: session)
        #expect(found.notes.map(\.title) == ["Garden"])
        #expect(found.notes.first?.path == "Garden.md")
        #expect(found.web.map(\.domain) == ["example.com", "me@example.com"])
        #expect(found.web.first?.label == "site")
        #expect(found.web.first?.openableURL?.absoluteString == "https://www.example.com/a?b=1")
        #expect(found.attachments.map(\.name) == ["pic.png", "doc.pdf", "data.zip"])
        #expect(found.attachments.map(\.group) == [.image, .pdf, .other])
        #expect(found.attachments.allSatisfy { $0.path != nil })
    }

    @Test func brokenLinksAreMarked() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let found = references("[[Nowhere#Part]] ![[lost.png]] ![x](gone/a.pdf)", in: session)
        #expect(found.notes.count == 1)
        #expect(found.notes[0].isBroken)
        #expect(found.notes[0].title == "Nowhere")
        #expect(found.notes[0].anchor == "#Part")
        #expect(found.attachments.map(\.isMissing) == [true, true])
        #expect(found.attachments.map(\.group) == [.image, .pdf])
    }

    @Test func sameTargetIsOneEntryWithCount() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let text = """
            [[Garden]]
            text [[garden|again]] and [[Garden#Plan]] and [[Garden#Plan]]
            [a](https://example.com) [b](https://example.com) ![[pic.png]] ![p](attachments/pic.png)
            [[Nowhere]] [[nowhere]]
            """
        let found = references(text, in: session)
        #expect(found.notes.map(\.count) == [2, 2, 2])
        #expect(found.notes.map(\.anchor) == [nil, "#Plan", nil])
        #expect(found.notes.map(\.line) == [0, 1, 3])
        #expect(found.web.count == 1)
        #expect(found.web[0].count == 2)
        #expect(found.web[0].label == "a")
        #expect(found.attachments.count == 1)
        #expect(found.attachments[0].count == 2)
    }

    @Test func linkToItselfIsNotListed() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let found = references("# Top\n[[#Top]] [[Inbox]] [x](#top)", in: session)
        #expect(found.notes.isEmpty)
    }

    @Test func ambiguousNameIsMarked() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let found = references("[[Todo]]", in: session)
        #expect(found.notes.count == 1)
        #expect(found.notes[0].isAmbiguous)
    }

    @Test func linksInCodeAndCommentsAreIgnored() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let text = "`[[Garden]]`\n\n```\n[[Garden]] [a](https://example.com)\n```\n\n%% [[Garden]] %%\n"
        let found = references(text, in: session)
        #expect(found == NoteReferences())
    }

    @Test func mermaidBlocksAndDiagramFilesAreDiagrams() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let text = [
            "Intro", "", "```mermaid", "flowchart TD", "  A --> B", "```", "", "![[flow.mmd]]", "", "```Mermaid", "",
            "sequenceDiagram", "```", "", "```swift", "let x = 1", "```", "",
        ].joined(separator: "\n")
        let found = references(text, in: session)
        let diagrams = found.attachments(in: .diagram)
        #expect(diagrams.count == 3)
        let blocks = diagrams.filter(\.isDiagramBlock)
        #expect(blocks.map(\.blockNumber) == [1, 2])
        #expect(blocks.map(\.name) == ["flowchart TD", "sequenceDiagram"])
        #expect(blocks.map(\.line) == [2, 9])
        let file = diagrams.first { !$0.isDiagramBlock }
        #expect(file?.path == "flow.mmd")
        #expect(file?.isMissing == false)
    }

    @Test func unsavedTextIsWhatCounts() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        #expect(references("nothing", in: session) == NoteReferences())
        #expect(references("[[Garden]]", in: session).notes.count == 1)
    }

    @Test func webDomainOfOddAddresses() {
        #expect(WebDomain.of("https://WWW.Example.com:8080/x") == "example.com")
        #expect(WebDomain.of("//cdn.example.org/a.js") == "cdn.example.org")
        #expect(WebDomain.of("mailto:me@example.com?subject=Hi") == "me@example.com")
        #expect(WebDomain.of("obsidian://open?vault=x") == "open")
        let odd = WebLink(url: "tel:+420123", label: nil, domain: "", line: 0, count: 1)
        #expect(odd.openableURL == nil)
        let relative = WebLink(url: "//example.com/a", label: nil, domain: "", line: 0, count: 1)
        #expect(relative.openableURL?.absoluteString == "https://example.com/a")
    }

    @Test func newNoteSpotIsNextToTheNote() {
        let plain = NoteReferences.newNoteSpot(for: "Idea", from: "Work/Inbox.md")
        #expect(plain.folder == "Work" && plain.name == "Idea")
        let nested = NoteReferences.newNoteSpot(for: "Sub/Idea", from: "Work/Inbox.md")
        #expect(nested.folder == "Work/Sub" && nested.name == "Idea")
        let root = NoteReferences.newNoteSpot(for: "Idea", from: "Inbox.md")
        #expect(root.folder == "" && root.name == "Idea")
    }

    @Test func openingBrokenLinkDoesNothingAndCreatingWritesNextToNote() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let broken = try #require(references("[[Fresh idea]]", in: session).notes.first)
        #expect(session.open(broken) == false)
        let path = await session.createNote(for: broken, from: "Inbox.md")
        #expect(path == "Fresh idea.md")
        let again = references("[[Fresh idea]]", in: session).notes.first
        #expect(again?.isBroken == false)
    }
}
