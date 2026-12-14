import Foundation
import Testing

@testable import PreviewKit

/// The scanner of the host must find the `!include` lines the bundled engine asks for. `plantuml-includes.json` is
/// read by `Web/test/plantuml-includes.test.js`, which runs the engine itself and checks `includes`; this test checks
/// the scanner against the same table: every line the engine asks for is found (unless the table says the host does
/// not answer it), and a line the engine never reads (a comment, a string, the middle of a line) is not found.
struct PlantUMLScannerConformanceTests {
    private struct Case: Decodable {
        var name: String
        var source: String
        /// The lines (trimmed) the engine asked for.
        var includes: [String]
        /// The lines below `!if`, `!ifdef` or `!ifndef`: the engine may or may not ask for them.
        var conditional: [String]?
        /// The lines the engine refuses itself (a network address) and the host answers with its own message.
        var hostOnly: [String]?
        /// The lines the engine asks for and the host does not answer (a comment before the directive).
        var notAnswered: [String]?
    }

    private static func cases() throws -> [Case] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Conformance/plantuml-includes.json")
        return try JSONDecoder().decode([Case].self, from: Data(contentsOf: url))
    }

    /// The lines the scanner takes for includes: all of them, the real ones and the conditional ones.
    private struct Found {
        var all = Set<String>()
        var real = Set<String>()
        var conditional = Set<String>()
    }

    private static func scan(_ source: String) -> Found {
        var scanner = PlantUMLLineScanner()
        var result = Found()
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            guard case .include(_, let isConditional) = scanner.scan(line) else { continue }
            let key = PlantUMLIncludeDirective.key(of: line)
            result.all.insert(key)
            if isConditional { result.conditional.insert(key) } else { result.real.insert(key) }
        }
        return result
    }

    @Test func theTableIsNotEmpty() throws {
        #expect(try Self.cases().count > 40)
    }

    @Test func theScannerFindsWhatTheEngineAsksFor() throws {
        for item in try Self.cases() {
            let found = Self.scan(item.source)
            let asked = Set(item.includes)
            let comment = Comment(rawValue: item.name)
            let answered = asked.subtracting(item.notAnswered ?? [])
            #expect(answered.isSubset(of: found.all), comment)
            // not in a branch that may not run: the engine asks for it, or refuses it itself
            #expect(found.real.isSubset(of: asked.union(item.hostOnly ?? [])), comment)
            #expect(found.all.subtracting(found.conditional).isSubset(of: asked.union(item.hostOnly ?? [])), comment)
            #expect(found.conditional == Set(item.conditional ?? []), comment)
        }
    }

    @Test func aMarkerInAStringNeverOpensAComment() {
        let found = Self.scan("!$marker = \"/'\"\n!include style.puml")
        #expect(found.real == ["!include style.puml"])
    }

    @Test func theArgumentLosesAClosedInlineComment() {
        let directive = PlantUMLIncludeDirective.parse("!include a.puml /' c '/")
        #expect(directive?.argument == "a.puml")
        #expect(PlantUMLIncludeDirective.parse("!include a.puml /' open")?.argument == "a.puml /' open")
    }
}
