import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct LinkSupportTests {
    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Inbox.md", "# Inbox\n\nSee [[Garden]] and [[Nowhere]] and [[Sad]].\n")
        try folder.write(
            "Garden.md",
            "---\naliases: [Sad]\n---\n# Garden\n\n## Plan\n\nPlant it. ^plant\n\n## Tools\n")
        try folder.write("A/Todo.md", "# Todo A\n")
        try folder.write("B/Todo.md", "# Todo B\n")
        try folder.write("Secret.md.n62lock", "locked bytes")
        try folder.writeBytes("attachments/pic.png", [1, 2, 3])
        return folder
    }

    private func context(
        _ stage: LinkCompletionContext.Stage = .note, query: String, embed: Bool = false
    ) -> LinkCompletionContext {
        LinkCompletionContext(
            stage: stage, isEmbed: embed, query: query, range: NSRange(location: 0, length: query.count),
            trailing: .closing)
    }

    private func link(_ target: String, kind: EditorLink.Kind = .wikilink, heading: String? = nil) -> EditorLink {
        EditorLink(kind: kind, range: NSRange(location: 0, length: 1), target: target, heading: heading)
    }

    @Test func suggestsNotesByNameAndAlias() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        await session.waitForIndex()
        _ = await eventually { !session.linkAliases.isEmpty }
        let byName = session.linkSuggestions(for: context(query: "gar"), from: "Inbox.md")
        #expect(byName.first?.title == "Garden")
        #expect(byName.first?.insertText == "Garden")
        let byAlias = session.linkSuggestions(for: context(query: "sad"), from: "Inbox.md")
        #expect(byAlias.first?.insertText == "Garden")
        #expect(byAlias.first?.detail == "= Sad")
    }

    @Test func aNameTwoNotesHaveIsWrittenWithItsFolder() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let found = session.linkSuggestions(for: context(query: "todo"), from: "Inbox.md")
        let noteInserts: Set<String> = Set(found.filter { $0.kind == .note }.map(\.insertText))
        #expect(noteInserts == ["A/Todo", "B/Todo"])
    }

    @Test func offersToCreateANoteThatDoesNotExist() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        session.createNoteSuggestionTitle = { "Create \($0)" }
        let found = session.linkSuggestions(for: context(query: "Brand new"), from: "Inbox.md")
        let create = try #require(found.last)
        #expect(create.kind == .create)
        #expect(create.title == "Create Brand new")
        #expect(create.insertText == "Brand new")
        // A note that exists is not offered for creation.
        let known = session.linkSuggestions(for: context(query: "Garden"), from: "Inbox.md")
        #expect(!known.contains { $0.kind == .create })
    }

    @Test func lockedNotesAreSuggestedByNameOnly() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let named = session.linkSuggestions(for: context(query: "secret"), from: "Inbox.md")
        #expect(named.first?.insertText == "Secret")
        let headings = session.linkSuggestions(for: context(.heading(note: "Secret"), query: ""), from: "Inbox.md")
        #expect(headings.isEmpty)
    }

    @Test func embedsOfferAttachments() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let found = session.linkSuggestions(for: context(query: "pic", embed: true), from: "Inbox.md")
        #expect(found.first?.kind == .attachment)
        #expect(found.first?.insertText == "pic.png")
        let plain = session.linkSuggestions(for: context(query: "pic"), from: "Inbox.md")
        #expect(!plain.contains { $0.kind == .attachment })
    }

    @Test func suggestsHeadingsAndBlocksOfTheTargetNote() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let headings = session.linkSuggestions(for: context(.heading(note: "Garden"), query: "pl"), from: "Inbox.md")
        #expect(headings.map(\.title) == ["Plan"])
        #expect(headings.first?.kind == .heading)
        let blocks = session.linkSuggestions(for: context(.block(note: "Garden"), query: ""), from: "Inbox.md")
        #expect(blocks.map(\.insertText) == ["plant"])
        #expect(blocks.first?.detail == "Plant it. ^plant")
        // By alias, too.
        _ = await eventually { !session.linkAliases.isEmpty }
        let viaAlias = session.linkSuggestions(for: context(.heading(note: "Sad"), query: ""), from: "Inbox.md")
        #expect(viaAlias.map(\.title) == ["Garden", "Plan", "Tools"])
    }

    @Test func linkStates() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        _ = await eventually { !session.linkAliases.isEmpty }
        #expect(session.linkState(of: link("Garden"), from: "Inbox.md") == .resolved)
        #expect(session.linkState(of: link("Nowhere"), from: "Inbox.md") == .unresolved)
        #expect(session.linkState(of: link("Sad"), from: "Inbox.md") == .resolved)
        #expect(session.linkState(of: link("A/Todo"), from: "Inbox.md") == .resolved)
        #expect(session.linkState(of: link("../Garden.md", kind: .markdown), from: "A/Todo.md") == .resolved)
        #expect(session.linkState(of: link("pic.png", kind: .embed), from: "Inbox.md") == .resolved)
        #expect(session.linkState(of: link("missing.png", kind: .embed), from: "Inbox.md") == .unresolved)
        // The same name in a folder beside the notes is as near for both: ambiguous from the root.
        #expect(session.linkState(of: link("Todo"), from: "Inbox.md") == .ambiguous)
    }

    @Test func openingALinkShowsTheNoteAtItsHeading() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        session.open("Inbox.md")
        #expect(await eventually { session.openNote?.path == "Inbox.md" })
        #expect(session.openLink(link("Garden", heading: "Tools"), from: "Inbox.md", inNewTab: false))
        #expect(await eventually { session.openNote?.path == "Garden.md" })
        // Lines of the editor: the stable ID adds one line to the frontmatter of Garden.md.
        #expect(session.targetLine(of: link("Garden", heading: "Tools"), in: "Garden.md") == .editor(10))
        #expect(
            session.targetLine(
                of: EditorLink(kind: .wikilink, range: NSRange(), target: "Garden", blockID: "plant"), in: "Garden.md")
                == .editor(8))
        #expect(session.targetLine(of: link("Garden"), in: "Garden.md") == nil)
        #expect(!session.openLink(link("Nowhere"), from: "Inbox.md", inNewTab: false))
    }

    @Test func commandOptionClickOpensANewTab() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        session.open("Inbox.md")
        #expect(await eventually { session.openNote?.path == "Inbox.md" })
        #expect(session.tabs.count == 1)
        #expect(session.openLink(link("Garden"), from: "Inbox.md", inNewTab: true))
        #expect(session.tabs.count == 2)
        #expect(await eventually { session.openNote?.path == "Garden.md" })
    }

    @Test func aLinkWrittenInAPropertyIsResolvedThroughAliases() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        session.open("Inbox.md")
        #expect(await eventually { session.openNote?.path == "Inbox.md" })
        await session.waitForIndex()
        #expect(await eventually { !session.linkAliases.isEmpty })
        #expect(session.openLink(written: "[[Sad]]"))
        #expect(await eventually { session.openNote?.path == "Garden.md" })
        #expect(session.openLink(written: "[[Inbox#Heading|shown]]"))
        #expect(await eventually { session.openNote?.path == "Inbox.md" })
        #expect(!session.openLink(written: "[[Nowhere]]"))
        // A heading in the link opens the note at that heading (line 5 of Garden.md).
        session.open("Inbox.md")
        #expect(await eventually { session.openNote?.path == "Inbox.md" })
        session.pendingReveal = nil
        #expect(session.openLink(written: "[[Sad#Plan]]"))
        #expect(session.pendingReveal?.path == "Garden.md" || session.openNote?.path == "Garden.md")
        if let pending = session.pendingReveal { #expect(pending.line == .disk(DiskLine(5))) }
    }

    @Test func theEditorOfAnOpenNoteIsWired() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        session.open("Inbox.md")
        #expect(await eventually { session.openNote != nil })
        // `[[Sad]]` is an alias of Garden: it is resolved only once the aliases have been read in the background.
        await session.waitForIndex()
        #expect(await eventually { !session.linkAliases.isEmpty })
        let editor = try #require(session.openNote).editor
        let states = editor.linkStates()
        #expect(states.map(\.link.target) == ["Nowhere"])
        #expect(states.first?.state == .unresolved)
    }

    @Test func aCreatedNoteIsWrittenBesidesTheNoteWithTheLink() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        session.createLinkedNote(named: "Fresh", besides: "A/Todo.md")
        #expect(await eventually { folder.exists("A/Fresh.md") })
        #expect(await eventually { session.root.item(at: "A/Fresh.md") != nil })
    }

    @Test func relativePathsLeaveNoRoomForEscapes() {
        #expect(VaultSession.relativePath("../B.md", from: "A/x.md") == "B.md")
        #expect(VaultSession.relativePath("./c/d.md", from: "A/x.md") == "A/c/d.md")
        #expect(VaultSession.relativePath("../../B.md", from: "A/x.md") == nil)
    }
}
