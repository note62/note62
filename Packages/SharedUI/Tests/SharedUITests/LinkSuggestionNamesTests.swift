import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

private func context(_ query: String, embed: Bool = false) -> LinkCompletionContext {
    LinkCompletionContext(
        stage: .note, isEmbed: embed, query: query,
        range: NSRange(location: 2, length: (query as NSString).length), trailing: .open)
}

@MainActor @Suite struct LinkSuggestionNamesTests {
    /// The notes come in the order quick open ranks them, whatever the query.
    @Test func theNotesAreRankedAsInQuickOpen() async throws {
        let folder = try TempFolder()
        for name in ["Garden.md", "Garden Plan.md", "Úkoly.md", "A/Meeting.md", "B/Meeting.md", "B/Go and plan.md"] {
            try folder.write(name, "text\n")
        }
        try folder.write("Zahrada.md", "---\naliases: [Green corner]\n---\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let candidates = VaultSession.candidates(tree: session.root, indexed: session.indexedNotes)

        for query in ["", "g", "gar", "gpl", "ukol", "meet", "green", "plan a", "b/", "nothing like this"] {
            let model = QuickOpenModel(candidates: candidates, limit: VaultSession.suggestionLimit)
            model.query = query
            let job = try #require(session.linkSuggestionJob(for: context(query)))
            let found = await Task.detached { job() }.value.filter { $0.kind == .note }
            #expect(found.map(\.title) == model.results.map(\.title), "query: \(query)")
            #expect(
                found.map(\.detail)
                    == model.results.map { hit in
                        hit.matchedAlias.map { "= \($0)" } ?? (hit.folder.isEmpty ? nil : hit.folder)
                    }, "query: \(query)")
        }
        let meetings = session.linkSuggestions(for: context("meet"), from: "Garden.md")
        #expect(meetings.map(\.insertText).filter { $0.hasSuffix("/Meeting") } == ["A/Meeting", "B/Meeting"])
    }

    @Test func aNewAndARenamedNoteAreSuggested() async throws {
        let folder = try TempFolder()
        try folder.write("Old name.md", "text\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        func titles() -> [String] {
            session.linkSuggestions(for: context("name"), from: "Old name.md").filter { $0.kind == .note }.map(\.title)
        }
        #expect(titles() == ["Old name"])

        try folder.write("Another name.md", "text\n")
        await session.handle([.changed("Another name.md")])
        await session.waitForIndex()
        #expect(titles().contains("Another name"))

        try FileManager.default.moveItem(
            at: folder.url.appendingPathComponent("Old name.md"),
            to: folder.url.appendingPathComponent("Fresh name.md"))
        await session.handle([.changed("Old name.md"), .changed("Fresh name.md")])
        await session.waitForIndex()
        #expect(titles().sorted() == ["Another name", "Fresh name"])
    }
}
