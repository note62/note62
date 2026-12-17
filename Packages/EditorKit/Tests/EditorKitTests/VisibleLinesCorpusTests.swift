import Foundation
import Testing

@testable import EditorKit

/// The generated corpus (`Web/scripts/visible-corpus.mjs`): documents put together from a grammar of the constructs of a
/// note, with the words the page shows on each of their lines. The editor must find the same words in the source of
/// every line, or a click in the page lands on another word. A difference that cannot be removed is a known one:
/// the corpus lists it with its reason (`known`) and the words the editor finds, and the test holds it to that (docs/04).
@Suite struct VisibleLinesCorpusTests {
    struct Corpus: Decodable {
        struct Entry: Decodable {
            var doc: String
            var words: [[String]]
        }

        struct Known: Decodable {
            var name: String
            var reason: String
            var doc: String
            var page: [[String]]
            var editor: [String: [String]]
        }

        var documents: [Entry]
        var known: [Known]
    }

    static let corpus: Corpus? = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let file = url.appendingPathComponent("Web/test/fixtures/visible-lines-generated.json")
        return (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Corpus.self, from: $0) }
    }()

    private func words(ofLine line: Int, in doc: String) -> [String] {
        let text = doc as NSString
        return VisibleLine(lineAt: SourceJump.lineStart(line, in: text), in: text).words
    }

    @Test func theEditorFindsTheWordsOfEveryLineOfTheCorpus() throws {
        let corpus = try #require(Self.corpus)
        #expect(corpus.documents.count >= 300)
        var differences = 0
        for entry in corpus.documents {
            for (line, expected) in entry.words.enumerated() where words(ofLine: line, in: entry.doc) != expected {
                differences += 1
                if differences <= 40 {
                    let source = entry.doc.split(separator: "\n", omittingEmptySubsequences: false)[line]
                    let shown = words(ofLine: line, in: entry.doc)
                    print("DIFF line \(line) \(String(source).debugDescription): page \(expected) editor \(shown)")
                }
            }
        }
        #expect(differences == 0, "\(differences) lines differ")
    }

    @Test func theKnownDifferencesAreStillThereAndAreWhatTheCorpusSays() throws {
        let corpus = try #require(Self.corpus)
        #expect(corpus.known.count >= 8)
        for known in corpus.known {
            var differs = false
            for (line, page) in known.page.enumerated() {
                let shown = words(ofLine: line, in: known.doc)
                #expect(
                    shown == (known.editor[String(line)] ?? page), "\(known.name), line \(line): editor finds \(shown)")
                if shown != page { differs = true }
            }
            #expect(differs, "\(known.name) no longer differs: take it out of the known ones")
        }
    }
}
