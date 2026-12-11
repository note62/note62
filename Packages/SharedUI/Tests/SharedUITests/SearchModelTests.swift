import Foundation
import Testing
import VaultKit

@testable import SharedUI

@Suite struct SearchQueryTests {
    @Test func wordsPhrasesAndOperators() {
        let query = SearchQuery("garden \"red tulips\" tag:#flowers path:Projects/Garden")
        #expect(query.words == ["garden"])
        #expect(query.phrases == ["red tulips"])
        #expect(query.tags == ["flowers"])
        #expect(query.paths == ["Projects/Garden"])
        #expect(query.text == "garden \"red tulips\"")
        #expect(!query.isEmpty)
    }

    @Test func emptyAndOperatorOnlyQueries() {
        #expect(SearchQuery("   ").isEmpty)
        #expect(SearchQuery("tag:").words == ["tag:"])
        let operators = SearchQuery("tag:project")
        #expect(operators.text.isEmpty)
        #expect(!operators.isEmpty)
    }

    @Test func quotedPathWithSpaces() {
        #expect(SearchQuery("path:\"My folder\"").paths == ["My folder"])
    }

    @Test func aQuotedPhraseWithAColonStaysAPhrase() {
        let query = SearchQuery("\"meeting at 10:30\" \"tag:x y\" tag:real path:\"My folder\"")
        #expect(query.phrases == ["meeting at 10:30", "tag:x y"])
        #expect(query.tags == ["real"])
        #expect(query.paths == ["My folder"])
        #expect(query.words.isEmpty)
        #expect(query.text == "\"meeting at 10:30\" \"tag:x y\"")
    }

    @Test func locatesTheLineWithMostWords() {
        let text = "# Title\nfirst line about gardens\nthe garden needs water\n\nwater only"
        #expect(LineLocator.firstLine(matching: SearchQuery("garden water"), in: text) == 2)
        #expect(LineLocator.firstLine(matching: SearchQuery("water"), in: text) == 2)
        #expect(LineLocator.firstLine(matching: SearchQuery("\"water only\""), in: text) == 4)
        #expect(LineLocator.firstLine(matching: SearchQuery("missing"), in: text) == nil)
        #expect(LineLocator.firstLine(matching: SearchQuery("tag:x"), in: text) == nil)
    }

    @Test func locatingIgnoresCaseAndDiacritics() {
        #expect(LineLocator.firstLine(matching: SearchQuery("ukol"), in: "a\nDůležitý ÚKOL\n") == 1)
    }

    @Test func crlfDoesNotShiftLines() {
        #expect(LineLocator.firstLine(matching: SearchQuery("two"), in: "one\r\ntwo\r\nthree") == 1)
    }
}

@MainActor
@Suite struct VaultSearchModelTests {
    private func sampleFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Inbox.md", "# Inbox\nBuy milk\nCall about the úkol today\n")
        try folder.write("Projects/Garden/Plan.md", "---\ntags: [garden]\n---\n# Plan\nPlant tulips in autumn\n")
        try folder.write("Projects/Overview.md", "# Overview\nTulips and tasks, a úkol list\n")
        return folder
    }

    private func search(_ model: VaultSearchModel, _ query: String) async {
        model.query = query
        await model.settle()
    }

    @Test func emptyQueryShowsNothing() async throws {
        let folder = try sampleFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = VaultSearchModel(session: session, debounce: .zero)
        #expect(model.phase == .idle)
        await search(model, "   ")
        #expect(model.results.isEmpty)
        #expect(model.phase == .idle)
    }

    @Test func findsTextIgnoringDiacriticsAndExplainsNoMatch() async throws {
        let folder = try sampleFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = VaultSearchModel(session: session, debounce: .zero)
        await search(model, "ukol")
        #expect(Set(model.results.map(\.path)) == ["Inbox.md", "Projects/Overview.md"])
        #expect(model.phase == .results)
        #expect(model.results.allSatisfy { !$0.snippet.isEmpty && !$0.highlights.isEmpty })
        await search(model, "nonexistentword")
        #expect(model.results.isEmpty)
        #expect(model.phase == .noResults)
    }

    @Test func searchesAsYouTypeWithAPrefix() async throws {
        let folder = try sampleFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = VaultSearchModel(session: session, debounce: .zero)
        await search(model, "tuli")
        #expect(Set(model.results.map(\.path)) == ["Projects/Garden/Plan.md", "Projects/Overview.md"])
    }

    @Test func pathAndTagOperatorsNarrowTheResults() async throws {
        let folder = try sampleFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = VaultSearchModel(session: session, debounce: .zero)
        await search(model, "tulips path:Garden")
        #expect(model.results.map(\.path) == ["Projects/Garden/Plan.md"])
        await search(model, "tulips tag:garden")
        #expect(model.results.map(\.path) == ["Projects/Garden/Plan.md"])
        // Operators alone list the notes they match.
        await search(model, "tag:garden")
        #expect(model.results.map(\.path) == ["Projects/Garden/Plan.md"])
        await search(model, "path:projects")
        #expect(model.results.count == 2)
        await search(model, "tag:nothing")
        #expect(model.phase == .noResults)
    }

    @Test func filtersApplyToMatchesBeyondTheFirstBatch() async throws {
        let folder = try TempFolder()
        for number in 1...9 { try folder.write("Other/N\(number).md", "---\ntags: [other]\n---\ncommon word\n") }
        try folder.write("Target/Z.md", "---\ntags: [target]\n---\ncommon word\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let index = try #require(session.index)
        // Only two ranked matches are fetched at a time and the note that passes the filter ranks last.
        let byPath = try await VaultSearchModel.find(SearchQuery("common path:Target"), index, limit: 5, batch: 2)
        #expect(byPath.map(\.path) == ["Target/Z.md"])
        let byTag = try await VaultSearchModel.find(SearchQuery("common tag:target"), index, limit: 5, batch: 2)
        #expect(byTag.map(\.path) == ["Target/Z.md"])
        let capped = try await VaultSearchModel.find(SearchQuery("common path:Other"), index, limit: 4, batch: 2)
        #expect(capped.count == 4)
        let none = try await VaultSearchModel.find(SearchQuery("common path:Nowhere"), index, limit: 5, batch: 2)
        #expect(none.isEmpty)
    }

    @Test func theIndexFollowsChangesOfTheFiles() async throws {
        let folder = try sampleFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = VaultSearchModel(session: session, debounce: .zero)
        await search(model, "zebra")
        #expect(model.results.isEmpty)
        let before = session.indexRevision
        try folder.write("Inbox.md", "# Inbox\nA zebra crossing\n")
        try folder.write("Zoo.md", "# Zoo\nzebra and more\n")
        #expect(await eventually { session.indexRevision > before })
        model.refresh()
        await model.settle()
        #expect(Set(model.results.map(\.path)) == ["Inbox.md", "Zoo.md"])
        try folder.remove("Zoo.md")
        let after = session.indexRevision
        #expect(await eventually { session.indexRevision > after })
        model.refresh()
        await model.settle()
        #expect(model.results.map(\.path) == ["Inbox.md"])
    }

    @Test func withoutAnIndexTheSearchIsUnavailable() async throws {
        let folder = try sampleFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = VaultSearchModel(session: session, debounce: .zero)
        await search(model, "tulips")
        #expect(model.phase == .unavailable)
    }

    @Test func aNewerQueryWinsOverAnOlderOne() async throws {
        let folder = try sampleFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = VaultSearchModel(session: session, debounce: .milliseconds(50))
        model.query = "milk"
        model.query = "tulips"
        await model.settle()
        #expect(Set(model.results.map(\.path)) == ["Projects/Garden/Plan.md", "Projects/Overview.md"])
    }

    @Test func selectionMovesAndOpeningShowsTheLine() async throws {
        let folder = try sampleFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = VaultSearchModel(session: session, debounce: .zero)
        await search(model, "milk")
        #expect(model.selected?.path == "Inbox.md")
        model.moveSelection(by: 5)
        #expect(model.selectedIndex == 0)
        await model.openSelected()
        #expect(session.selection == "Inbox.md")
        #expect(await eventually { session.openNote?.path == "Inbox.md" })
        // No text view is attached here: the request waits in the editor session for one.
        let note = try #require(session.openNote)
        let buffer = RecordingBuffer()
        note.editor.attach(buffer)
        #expect(buffer.revealed.map(\.location) == [8])
    }
}
