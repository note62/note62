import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct NoteReferencesTests {
    private func session(_ folder: TempFolder) async throws -> VaultSession {
        try folder.write("Inbox.md", "# Inbox\n")
        try folder.write("Garden.md", "---\naliases: [Sad]\n---\n# Garden\n\n## Plan\n\nPlant it. ^plant\n")
        try folder.write("Work/Inbox.md", "# Work inbox\n")
        try folder.write("Secret.md.n62lock", "locked bytes")
        try folder.writeBytes("attachments/secret.png.n62lock", [1, 2, 3])
        try folder.write("A/Todo.md", "# Todo A\n")
        try folder.write("B/Todo.md", "# Todo B\n")
        try folder.writeBytes("attachments/pic.png", [1, 2, 3])
        try folder.writeBytes("attachments/doc.pdf", [1, 2, 3])
        try folder.writeBytes("attachments/data.zip", [1, 2, 3])
        try folder.write("flow.mmd", "graph TD\n")
        return try await makeIndexedSession(folder)
    }

    private func references(
        _ text: String, in session: VaultSession, note: String = "Inbox.md"
    ) async -> NoteReferences {
        await session.noteReferences(forText: text, note: note)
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
        let found = await references(text, in: session)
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
        let found = await references("[[Nowhere#Part]] ![[lost.png]] ![x](gone/a.pdf)", in: session)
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
        let found = await references(text, in: session)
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
        let found = await references("# Top\n[[#Top]] [[Inbox]] [x](#top)", in: session)
        #expect(found.notes.isEmpty)
    }

    @Test func ambiguousNameIsMarked() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let found = await references("[[Todo]]", in: session)
        #expect(found.notes.count == 1)
        #expect(found.notes[0].isAmbiguous)
    }

    @Test func linksInCodeAndCommentsAreIgnored() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let text = "`[[Garden]]`\n\n```\n[[Garden]] [a](https://example.com)\n```\n\n%% [[Garden]] %%\n"
        let found = await references(text, in: session)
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
        let found = await references(text, in: session)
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

    @Test func allDiagramKindsAreListedInTextOrder() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let text = [
            "```mermaid", "flowchart TD", "```", "", "```plantuml", "@startuml", "```", "",
            "```dot", "digraph Build {", "```", "", "```graphviz", "", "graph G {", "```", "",
            "```markmap", "# Root", "```", "", "```math", "x^2", "```", "", "$$", "y", "$$", "",
            "```tasks", "not done", "```", "", "```swift", "let x = 1", "```", "",
        ].joined(separator: "\n")
        let blocks = await references(text, in: session).attachments(in: .diagram)
        #expect(blocks.map(\.blockNumber) == [1, 2, 3, 4, 5])
        #expect(blocks.compactMap(\.blockKindName) == ["Mermaid", "PlantUML", "Graphviz", "Graphviz", "Markmap"])
        #expect(blocks.map(\.name) == ["flowchart TD", "@startuml", "digraph Build {", "graph G {", "# Root"])
        #expect(blocks.map(\.line) == [0, 4, 8, 12, 17])
    }

    @Test func emptyAndUnclosedDiagramBlocksAreStillListed() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let text = "```dot\n```\n\n```markmap\n# Open\n- item"
        let blocks = await references(text, in: session).attachments(in: .diagram)
        #expect(blocks.map(\.blockNumber) == [1, 2])
        #expect(blocks.map(\.name) == ["", "# Open"])
        #expect(blocks.compactMap(\.blockKindName) == ["Graphviz", "Markmap"])
    }

    @Test func displayFormulasAreListedInTheirOwnSection() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let text = [
            "Inline $a+b$ is not listed.", "", "$$", "", "  E = mc^2", "$$", "", "$$x^2$$", "",
            "```mermaid", "flowchart TD", "```", "", "```math", "y", "```", "",
            "```swift", "$$", "z", "$$", "```", "", "    $$", "    w", "    $$", "", "%% $$", "c", "$$ %%", "",
        ].joined(separator: "\n")
        let result = await references(text, in: session)
        let formulas = result.attachments(in: .formula)
        #expect(formulas.map(\.blockNumber) == [1, 2])
        #expect(formulas.map(\.name) == ["E = mc^2", "x^2"])
        #expect(formulas.map(\.line) == [2, 7])
        #expect(formulas.allSatisfy { $0.isFormulaBlock && !$0.isDiagramBlock && $0.isBlock })
        // diagrams stay diagrams only
        #expect(result.attachments(in: .diagram).map(\.name) == ["flowchart TD"])
    }

    @Test func unclosedFormulaAndNoFormulasAreHandled() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let none = await references("Text with $x$ and nothing else", in: session)
        #expect(none.attachments(in: .formula).isEmpty)
        let open = await references("$$\nx^2\n$$\n\n$$\ny", in: session).attachments(in: .formula)
        #expect(open.map(\.name) == ["x^2"])
    }

    @Test func unsavedTextIsWhatCounts() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        #expect(await references("nothing", in: session) == NoteReferences())
        #expect(await references("[[Garden]]", in: session).notes.count == 1)
    }

    @Test func webDomainOfOddAddresses() {
        #expect(WebDomain.of("https://WWW.Example.com:8080/x") == "example.com")
        #expect(WebDomain.of("//cdn.example.org/a.js") == "cdn.example.org")
        #expect(WebDomain.of("mailto:me@example.com?subject=Hi") == "me@example.com")
        #expect(WebDomain.of("obsidian://open?vault=x") == "obsidian:")
        #expect(WebDomain.of("tel:+420123") == "tel:")
        let odd = WebLink(url: "tel:+420123", label: nil, domain: "", line: 0, count: 1)
        #expect(odd.openableURL == nil)
        let relative = WebLink(url: "//example.com/a", label: nil, domain: "", line: 0, count: 1)
        #expect(relative.openableURL?.absoluteString == "https://example.com/a")
    }

    @Test func newNoteSpotIsNextToTheNote() {
        let plain = NoteReferences.newNoteSpot(for: "Idea", from: "Work/Inbox.md")
        #expect(plain?.folder == "Work" && plain?.name == "Idea")
        let nested = NoteReferences.newNoteSpot(for: "Sub/Idea", from: "Work/Inbox.md")
        #expect(nested?.folder == "Work/Sub" && nested?.name == "Idea")
        let root = NoteReferences.newNoteSpot(for: "Idea", from: "Inbox.md")
        #expect(root?.folder == "" && root?.name == "Idea")
        let fromRoot = NoteReferences.newNoteSpot(for: "/Top/Idea", from: "Work/Inbox.md")
        #expect(fromRoot?.folder == "Top" && fromRoot?.name == "Idea")
        #expect(NoteReferences.newNoteSpot(for: "../x", from: "Work/Inbox.md") == nil)
    }

    @Test func newNoteSpotOfAMarkdownLinkFollowsThePath() {
        let up = NoteReferences.newNoteSpot(for: "../Idea.md", isMarkdown: true, from: "Work/Deep/Inbox.md")
        #expect(up?.folder == "Work" && up?.name == "Idea")
        let top = NoteReferences.newNoteSpot(for: "/Top/Idea.md", isMarkdown: true, from: "Work/Inbox.md")
        #expect(top?.folder == "Top" && top?.name == "Idea")
        let beside = NoteReferences.newNoteSpot(for: "Idea.md", isMarkdown: true, from: "Work/Inbox.md")
        #expect(beside?.folder == "Work" && beside?.name == "Idea")
        #expect(NoteReferences.newNoteSpot(for: "../../Idea.md", isMarkdown: true, from: "Work/Inbox.md") == nil)
    }

    @Test func markdownLinksWithDotsResolveAndBrokenOnesSayWhereTheyGo() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let text = "[a](../Garden.md) [b](../Nope.md) [c](../../Out.md)"
        let found = await references(text, in: session, note: "Work/Inbox.md")
        #expect(found.notes.map(\.title) == ["Garden", "Nope", "Out"])
        #expect(found.notes.map(\.isBroken) == [false, true, true])
        #expect(found.notes[1].newNoteSpot(from: "Work/Inbox.md")?.name == "Nope")
        #expect(found.notes[1].newNoteSpot(from: "Work/Inbox.md")?.folder == "")
        #expect(found.notes[2].newNoteSpot(from: "Work/Inbox.md") == nil)
    }

    @Test func aliasResolvesOnceTheAliasesAreRead() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        #expect(session.linkRevision > 0)
        let found = await references("[[Sad]]", in: session)
        #expect(found.notes.count == 1)
        #expect(found.notes[0].path == "Garden.md")
        #expect(found.notes[0].isBroken == false)
    }

    @Test func protectedAttachmentAndLockedNoteShowTheirPlainNames() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let found = await references("![[secret.png]] [[Secret]]", in: session)
        #expect(found.attachments.map(\.name) == ["secret.png"])
        #expect(found.attachments.map(\.group) == [.image])
        #expect(found.attachments.first?.path == "attachments/secret.png.n62lock")
        #expect(found.notes.map(\.title) == ["Secret"])
        #expect(found.notes.first?.path == "Secret.md.n62lock")
    }

    @Test func bareAddressesAndAutolinksAreWebLinks() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let text = """
            See https://example.com/a and <https://example.org/b> or www.example.net.
            Again [x](https://example.com/a) and `https://code.example.com` here.
            """
        let found = await references(text, in: session)
        #expect(found.web.map(\.url) == ["https://example.com/a", "https://example.org/b", "www.example.net"])
        #expect(found.web.map(\.count) == [2, 1, 1])
        #expect(found.web.map(\.domain) == ["example.com", "example.org", "example.net"])
        #expect(found.web[2].openableURL?.absoluteString == "https://www.example.net")
        #expect(found.web.map(\.line) == [0, 0, 0])
    }

    @Test func bareEmailIsTheSameAsAMailtoLink() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let text = "Write me@example.com or <me@example.com> or [mail](mailto:me@example.com)."
        let found = await references(text, in: session)
        #expect(found.web.count == 1)
        #expect(found.web[0].url == "mailto:me@example.com")
        #expect(found.web[0].domain == "me@example.com")
        #expect(found.web[0].count == 3)
        #expect(found.web[0].openableURL?.absoluteString == "mailto:me@example.com")
    }

    @Test func targetsThatDifferInCaseOnlyStaySeparateEntries() {
        func leaf(_ path: String, _ kind: TreeItem.Kind) -> TreeItem {
            TreeItem(id: path, name: (path as NSString).lastPathComponent, kind: kind)
        }
        let root = TreeItem(
            id: "", name: "", kind: .folder,
            children: [
                leaf("Inbox.md", .note), leaf("A.md", .note), leaf("a.md", .note), leaf("x/P.png", .attachment),
                leaf("x/p.png", .attachment),
            ])
        let resolver = LinkResolver(index: NoteLinkIndex(root: root), aliases: [:])
        let found = NoteReferences.make(
            text: "[[A]] [[a]] ![[x/P.png]] ![[x/p.png]]", note: "Inbox.md", resolver: resolver)
        #expect(Set(found.notes.compactMap(\.path)) == ["A.md", "a.md"])
        #expect(Set(found.attachments.compactMap(\.path)) == ["x/P.png", "x/p.png"])
    }

    @Test func labelOfAWebLinkIsPlainText() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let found = await references("[**Bold** `code` snake\\_case](https://a.example.com)", in: session)
        #expect(found.web.first?.label == "Bold code snake_case")
    }

    @Test func openingBrokenLinkDoesNothingAndCreatingWritesNextToNote() async throws {
        let folder = try TempFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let broken = try #require(await references("[[Fresh idea]]", in: session).notes.first)
        #expect(session.open(broken) == false)
        let path = await session.createNote(for: broken, from: "Inbox.md")
        #expect(path == "Fresh idea.md")
        let again = await references("[[Fresh idea]]", in: session).notes.first
        #expect(again?.isBroken == false)
    }
}
