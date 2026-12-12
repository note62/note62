import Foundation
import Testing

@testable import MarkdownKit

/// MarkdownKit against markdown-it with the configuration of the preview (issue #172): the same inputs (the examples
/// of both specs and the notes of `Fixtures/SampleVault`) are rendered by the preview (`Web/scripts/conformance-
/// signatures.mjs`, whose result is `markdown-it-signatures.json`; `npm test` in `Web/` checks that it is current)
/// and counted the way ``ConformanceSignature`` counts; MarkdownKit's counts must be the same, except for the
/// differences written in `known-differences.json`. Where editor and preview differ, the editor shows something
/// else than the preview, and the index finds something else than the preview shows.
@Suite(.serialized) struct MarkdownItDifferentialTests {
    private static let sampleVault = ConformanceFixtures.directory.deletingLastPathComponent()
        .appendingPathComponent("SampleVault")

    private static func previewSignatures() throws -> [String: ConformanceSignature] {
        let raw = try JSONDecoder().decode(
            [String: [String: Int]].self, from: ConformanceFixtures.load("markdown-it-signatures.json"))
        return raw.mapValues { ConformanceSignature($0) }
    }

    private static func outcome() throws -> ConformanceOutcome {
        let preview = try previewSignatures()
        var outcome = ConformanceOutcome(suite: "markdown-it")
        for (suite, file) in [("commonmark", ConformanceFixtures.commonMark), ("gfm", ConformanceFixtures.gfm)] {
            for example in try ConformanceFixtures.examples(file) {
                let input = "\(suite):\(example.example)"
                let reference = try #require(preview[input], "no signature of \(input): regenerate the file")
                outcome.record(
                    input: input, section: "spec \(suite): \(example.section)", markdown: example.markdown,
                    keys: reference.differences(from: ConformanceSignature(markdown: example.markdown)))
            }
        }
        for example in try ConformanceFixtures.extras() {
            let input = "note62:\(example.example)"
            let reference = try #require(preview[input], "no signature of \(input): regenerate the file")
            outcome.record(
                input: input, section: "note62: \(example.section)", markdown: example.markdown,
                keys: reference.differences(from: ConformanceSignature(markdown: example.markdown)))
        }
        for (path, text) in try sampleNotes() {
            let input = "vault:\(path)"
            let reference = try #require(preview[input], "no signature of \(input): regenerate the file")
            outcome.record(
                input: input, section: "SampleVault", markdown: text,
                keys: reference.differences(from: ConformanceSignature(markdown: text)))
        }
        return outcome
    }

    private static func sampleNotes() throws -> [(path: String, text: String)] {
        guard let walker = FileManager.default.enumerator(at: sampleVault, includingPropertiesForKeys: nil) else {
            return []
        }
        var notes: [(String, String)] = []
        for case let url as URL in walker where url.pathExtension == "md" {
            let path = String(url.path.dropFirst(sampleVault.path.count + 1))
            notes.append((path, try String(contentsOf: url, encoding: .utf8)))
        }
        return notes.sorted { $0.0 < $1.0 }
    }

    @Test func agreesWithThePreviewExceptForTheKnownDifferences() throws {
        let outcome = try Self.outcome()
        print(outcome.summary)
        let problems = try KnownDifferences.verify(outcome)
        #expect(problems.isEmpty, "\(problems.joined(separator: "\n"))")
    }

    @Test func everyInputHasASignature() throws {
        let preview = try Self.previewSignatures()
        let inputs = try Self.sampleNotes().map { "vault:\($0.path)" }
        #expect(inputs.count > 20)
        #expect(inputs.allSatisfy { preview[$0] != nil })
    }
}
