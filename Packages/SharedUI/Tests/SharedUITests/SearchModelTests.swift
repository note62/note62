import Foundation
import IndexKit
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

    /// The Turkish letters are one letter like in the index (#1571).
    @Test func locatingTakesTheTurkishLettersAsOne() {
        for query in ["kapı izin", "KAPI İZİN", "kapi ızın"] {
            #expect(LineLocator.firstLine(matching: SearchQuery(query), in: "a\nKAPI, kapı, izin\n") == 1, "\(query)")
        }
        #expect(FuzzyMatcher.score(words: FuzzyMatcher.words("ISPARTA"), in: "ısparta gezisi") != nil)
        #expect(FuzzyMatcher.fold("Příliš žluťoučký kůň IN") == "prilis zlutoucky kun in")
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

    @Test func theMeaningFindsNotesWithoutTheWordsAndTheLineIsKept() async throws {
        let folder = try TempFolder()
        try folder.write("Bike.md", "# Bike\n\nIntro line.\n\n## Service\n\nReplace the chain and the brakes.\n")
        try folder.write("Garden.md", "# Garden\n\nWater the tomatoes in the morning.\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let index = try #require(session.index)
        let embedder = SearchTopicEmbedder()
        try await IndexEnricher(vault: session.vault, index: index, embedder: embedder, extractor: nil).run()
        // "bicycle" is in no note.
        let words = try await VaultSearchModel.find(SearchQuery("bicycle repair"), index, limit: 5)
        #expect(words.isEmpty)
        let meaning = try await VaultSearchModel.find(
            SearchQuery("bicycle repair"), index, limit: 5, embedder: embedder)
        #expect(meaning.first?.path == "Bike.md")
        #expect(meaning.first?.line == 6)
        #expect(meaning.first?.highlights.isEmpty == true)
        let exact = try await VaultSearchModel.find(
            SearchQuery("bicycle repair"), index, limit: 5, embedder: embedder, mode: .exact)
        #expect(exact.isEmpty)
        // The filters of the query still apply to the notes found by their meaning.
        let filtered = try await VaultSearchModel.find(
            SearchQuery("bicycle repair path:Garden"), index, limit: 5, embedder: embedder)
        #expect(filtered.allSatisfy { $0.path == "Garden.md" })
    }

    @Test func switchingTheSearchByMeaningOffRemovesWhatItMadeAtOnce() async throws {
        let folder = try TempFolder()
        try folder.write("Bike.md", "# Bike\n\nReplace the chain. ![[scan.png]]\n")
        try folder.writeBytes("scan.png", [1, 2, 3])
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let index = try #require(session.index)
        let embedder = SearchTopicEmbedder()
        let extractor = SearchTextExtractor(text: "tajnaslovokolibrik")
        try await IndexEnricher(vault: session.vault, index: index, embedder: embedder, extractor: extractor).run()
        session.enrichment = .system
        session.embedder = embedder
        #expect(try await index.embeddingStatus().embedded > 0)
        #expect(try await index.searchAttachments("tajnaslovokolibrik").count == 1)

        session.setEnrichment(.none)
        // At once: the search has no model and the text of attachments is not used any more.
        #expect(session.enrichment == .none && session.embedder == nil && !session.isEnriching)
        let model = VaultSearchModel(session: session, debounce: .zero)
        await search(model, "tajnaslovokolibrik")
        #expect(model.results.isEmpty)
        // Then it is removed from the index, and from its files.
        await session.enrichmentJob.settle?.value
        #expect(try await index.embeddingStatus().embedded == 0)
        #expect(try await index.searchAttachments("tajnaslovokolibrik").isEmpty)
        // Chunks of the notes stay: they are part of indexing, not of the work that was switched off.
        #expect(try await index.embeddingStatus().chunks > 0)
    }

    @Test func aVaultOpenedWithTheSearchByMeaningOffForgetsWhatAnEarlierRunLeft() async throws {
        let folder = try TempFolder()
        try folder.write("Bike.md", "# Bike\n\nReplace the chain. ![[scan.png]]\n")
        try folder.writeBytes("scan.png", [1, 2, 3])
        let vault = try Vault.open(at: folder.url)
        let indexFolder = folder.url.deletingLastPathComponent().appendingPathComponent("index-" + UUID().uuidString)
        // The earlier run (the setting was on): vectors and the text of the picture are in the index.
        let first = VaultSession(
            vault: vault, indexLocation: .directory(indexFolder), dayNotifications: NotificationCenter())
        await first.start()
        await first.waitForIndex()
        let firstIndex = try #require(first.index)
        try await IndexEnricher(
            vault: vault, index: firstIndex, embedder: SearchTopicEmbedder(),
            extractor: SearchTextExtractor(text: "tajnaslovokolibrik")
        ).run()
        #expect(try await firstIndex.hasEnrichment())
        first.stop()
        // The app starts again with the setting off: nothing may stay in the index.
        let second = VaultSession(
            vault: vault, indexLocation: .directory(indexFolder), dayNotifications: NotificationCenter())
        defer { second.stop() }
        await second.start()
        await second.waitForIndex()
        await second.enrichmentJob.settle?.value
        let index = try #require(second.index)
        #expect(try await !index.hasEnrichment())
        #expect(try await index.searchAttachments("tajnaslovokolibrik").isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func anOpenSearchIsToldWhenTheBackgroundWorkAddsSomething() async throws {
        let folder = try TempFolder()
        try folder.write("Bike.md", "# Bike\n\nReplace the chain. ![[scan.png]]\n")
        try folder.writeBytes("scan.png", [1, 2, 3])
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let index = try #require(session.index)
        let indexRevision = session.indexRevision
        let before = session.searchRevision
        let watcher = await session.watchEnrichmentProgress(index: index, interval: .milliseconds(20))
        defer { watcher.cancel() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.searchRevision == before)  // nothing new, nothing to search again
        try await IndexEnricher(
            vault: session.vault, index: index, embedder: SearchTopicEmbedder(),
            extractor: SearchTextExtractor(text: "slovo")
        ).run()
        #expect(
            await waitUntil(watching: { _ = session.searchRevision }, until: { session.searchRevision > before }),
            "the open search was not told about the new content")
        // The other observers of the index are left alone.
        #expect(session.indexRevision == indexRevision)
    }

    @Test func theRankingSwitchSearchesAgain() async throws {
        let folder = try TempFolder()
        try folder.write("Bike.md", "# Bike\n\nReplace the chain.\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = VaultSearchModel(session: session, debounce: .zero)
        await search(model, "chain")
        #expect(model.results.map(\.path) == ["Bike.md"])
        // Without a model on the device the semantic mode says so instead of showing nothing.
        model.ranking = .semantic
        await model.settle()
        guard case .failed = model.phase else {
            Issue.record("expected a failure, got \(model.phase)")
            return
        }
        model.ranking = .exact
        await model.settle()
        #expect(model.results.map(\.path) == ["Bike.md"])
    }

    @Test func aRankingThatNeedsTheModelFallsBackWhenTheModelIsGone() async throws {
        let folder = try TempFolder()
        try folder.write("Bike.md", "# Bike\n\nReplace the chain.\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = VaultSearchModel(session: session, debounce: .zero)
        await search(model, "chain")
        model.ranking = .semantic
        await model.settle()
        // No model: the search by meaning is not offered, so the open search goes back to the combined ranking.
        model.resetRankingIfUnavailable()
        await model.settle()
        #expect(model.ranking == .hybrid)
        #expect(model.results.map(\.path) == ["Bike.md"])
        // The other rankings stay as they are.
        model.ranking = .exact
        model.resetRankingIfUnavailable()
        #expect(model.ranking == .exact)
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
        // The line of the file is below the stable ID the editor shows.
        let frontmatter = newIDFrontmatterLength
        #expect(buffer.revealed.map(\.location) == [frontmatter + 8])
    }
}

/// Words of one topic add to one component (by prefix), the others to components of their own.
struct SearchTopicEmbedder: TextEmbedder {
    let modelID = "search-topics.1"
    let dimension = 16
    private static let topics = [
        ["bicycl", "bike", "chain", "brake", "repair", "replace"], ["garden", "tomato", "water"],
    ]

    func embed(_ text: String) throws -> [Float] {
        var vector = [Float](repeating: 0, count: dimension)
        for word in text.lowercased().split(whereSeparator: { !$0.isLetter }) {
            if let topic = Self.topics.firstIndex(where: { $0.contains { word.hasPrefix($0) } }) {
                vector[topic] += 1
            } else {
                vector[2 + word.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 1_000_003 } % 14] += 0.3
            }
        }
        let length = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard length > 0 else { throw EmbeddingError("no words") }
        return vector.map { $0 / length }
    }
}

/// Gives every image the same text, without Vision.
struct SearchTextExtractor: AttachmentTextExtractor {
    var text: String

    func extractText(from url: URL, kind: String, control: ExtractionControl) throws -> ExtractedText? {
        ExtractedText(source: "ocr", text: text)
    }
}
