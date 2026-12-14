import Foundation
import Testing
import WebKit

@testable import PreviewKit

/// `!include` in a real `WKWebView`: the page draws the diagram from the text that the resolver found, and the CSP
/// stays as it is (nothing is fetched).
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct PlantUMLIncludePageTests {
    typealias Includes = [String: [String: PreviewDiagramInclude]]

    private func resolve(_ note: String, files: [String: String], path: String) -> [String: PreviewDiagramInclude] {
        // The host takes the blocks from the Markdown parser (SharedUI); these notes are plain enough to split.
        let blocks = note.components(separatedBy: "```plantuml\n").dropFirst().map { part in
            let body = part.components(separatedBy: "```").first ?? ""
            return body.split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.hasPrefix("> ") ? String($0.dropFirst(2)) : String($0) }.joined(separator: "\n")
        }
        return PlantUMLIncludeResolver { files[$0].map { .text($0) } ?? .notFound }.resolve(blocks: blocks, from: path)
    }

    /// The key of an answer for `line` in the block `block` (the page asks by the block and the line).
    private func key(_ block: String, _ line: String) -> String {
        PlantUMLIncludeResolver.answerKey(block: block, line: line)
    }

    private func scoped(_ note: String, files: [String: String] = [:], path: String = "N.md") -> Includes {
        [path: resolve(note, files: files, path: path)]
    }

    @Test func c4DiagramFromTheBundledLibraryDrawsOffline() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let note = """
            ```plantuml
            @startuml
            !include <C4/C4_Container>
            Person(user, "Čtenář")
            System_Boundary(app, "Note62") {
              Container(editor, "Editor", "Swift")
            }
            Rel(user, editor, "píše")
            @enduml
            ```

            ```plantuml
            @startuml
            !include https://raw.githubusercontent.com/plantuml-stdlib/C4-PlantUML/master/C4_Context.puml
            Person(p, "Osoba")
            @enduml
            ```
            """
        harness.controller.environment = PreviewEnvironment(diagramIncludes: scoped(note))
        try await harness.render(note, note: "N.md")
        // Both diagrams are drawn by the engine of the page; the first one loads the library, which a loaded runner
        // needs far longer for than the 20 s that `diagramsIdle` gives.
        #expect(await harness.waitForDiagrams(svgs: 2))
        #expect(
            harness.number(
                await harness.js("return document.querySelectorAll('.diagram[data-kind=plantuml] svg').length")) == 2)
        #expect(harness.number(await harness.js("return document.querySelectorAll('.diagram-error').length")) == 0)
        let text =
            await harness.js("return document.querySelector('.diagram[data-kind=plantuml]').textContent") as? String
        #expect(text?.contains("Čtenář") == true && text?.contains("Editor") == true, "\(text ?? "")")
        #expect(harness.controller.consoleMessages.isEmpty, "\(harness.controller.consoleMessages)")
    }

    @Test func fileOfTheVaultIsIncludedAndAChangeDrawsTheDiagramAgain() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let note = "```plantuml\n@startuml\n!include style.puml\nAlice -> Bob : hi\n@enduml\n```\n"
        harness.controller.environment = PreviewEnvironment(
            diagramIncludes: scoped(note, files: ["style.puml": "skinparam backgroundColor #FFFF00"]))
        try await harness.render(note, note: "N.md")
        await harness.diagramsIdle()
        let before = harness.number(await harness.js("return window.note62.stats().rendered"))
        #expect(
            harness.number(await harness.js("return document.querySelectorAll('.diagram svg').length")) == 1)
        harness.controller.environment = PreviewEnvironment(
            diagramIncludes: scoped(note, files: ["style.puml": "skinparam backgroundColor #00FF00"]))
        try await harness.render(note, note: "N.md")
        await harness.diagramsIdle()
        let after = harness.number(await harness.js("return window.note62.stats().rendered"))
        #expect(after == before + 1, "the included file changed, so the diagram is drawn again")
    }

    @Test func missingFileAndRemoteAddressShowTheMessageInPlaceOfTheDiagram() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let note =
            "```plantuml\n!include missing.puml\n```\n\n```plantuml\n!include https://example.com/x.puml\n```\n"
        harness.controller.environment = PreviewEnvironment(diagramIncludes: scoped(note))
        try await harness.render(note, note: "N.md")
        await harness.diagramsIdle()
        #expect(harness.number(await harness.js("return document.querySelectorAll('.diagram-error').length")) == 2)
        #expect(harness.number(await harness.js("return document.querySelectorAll('.diagram svg').length")) == 0)
        #expect(harness.controller.consoleMessages.isEmpty, "\(harness.controller.consoleMessages)")
    }

    @Test func diagramWaitsForTheAnswerOfTheHostInsteadOfAskingTheEngine() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        try await harness.render("```plantuml\n!include <C4/C4_Context>\n```\n", note: "N.md")
        await harness.diagramsIdle()
        #expect(harness.number(await harness.js("return window.note62.stats().rendered")) == 0)
        #expect(harness.number(await harness.js("return document.querySelectorAll('.diagram svg').length")) == 0)
    }

    @Test func anAnswerThatTurnsIntoAnErrorReplacesTheDrawnDiagramAndThePlaceholder() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let note = "```plantuml\n@startuml\n!include style.puml\nAlice -> Bob : hi\n@enduml\n```\n"
        let line = key("@startuml\n!include style.puml\nAlice -> Bob : hi\n@enduml", "!include style.puml")
        // waiting for the host
        try await harness.render(note, note: "N.md")
        await harness.diagramsIdle()
        #expect(harness.number(await harness.js("return document.querySelectorAll('.diagram svg').length")) == 0)
        // answered with a file
        harness.controller.environment = PreviewEnvironment(diagramIncludes: [
            "N.md": [line: PreviewDiagramInclude(text: "skinparam x 1")]
        ])
        try await harness.render(note, note: "N.md")
        await harness.diagramsIdle()
        #expect(harness.number(await harness.js("return document.querySelectorAll('.diagram svg').length")) == 1)
        // the file is gone: the picture goes, the message comes
        harness.controller.environment = PreviewEnvironment(diagramIncludes: [
            "N.md": [line: PreviewDiagramInclude(error: "chybí")]
        ])
        try await harness.render(note, note: "N.md")
        await harness.diagramsIdle()
        #expect(harness.number(await harness.js("return document.querySelectorAll('.diagram svg').length")) == 0)
        #expect(harness.number(await harness.js("return document.querySelectorAll('.diagram-error').length")) == 1)
        // and it comes back
        harness.controller.environment = PreviewEnvironment(diagramIncludes: [
            "N.md": [line: PreviewDiagramInclude(text: "skinparam x 2")]
        ])
        try await harness.render(note, note: "N.md")
        await harness.diagramsIdle()
        #expect(harness.number(await harness.js("return document.querySelectorAll('.diagram svg').length")) == 1)
        #expect(harness.number(await harness.js("return document.querySelectorAll('.diagram-error').length")) == 0)
        // a pending placeholder is replaced by the message as well
        let waiting = "```plantuml\n!include other.puml\n```\n"
        let otherKey = key("!include other.puml", "!include other.puml")
        harness.controller.environment = PreviewEnvironment()
        try await harness.render(waiting, note: "N.md")
        harness.controller.environment = PreviewEnvironment(
            diagramIncludes: ["N.md": [otherKey: PreviewDiagramInclude(error: "chybí")]])
        try await harness.render(waiting, note: "N.md")
        #expect(harness.number(await harness.js("return document.querySelectorAll('.diagram-error').length")) == 1)
    }

    @Test func includedDiagramFileWithDelimitersAndABranchThatIsNotTakenDrawFine() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let note = """
            > ```plantuml
            > @startuml
            > !include whole.puml
            > !if (1==0)
            > !include missing.puml
            > !endif
            > /'
            > !include also-missing.puml
            > '/
            > @enduml
            > ```
            """
        let files = ["whole.puml": "@startuml\nAlice -> Bob : hi\n@enduml"]
        harness.controller.environment = PreviewEnvironment(diagramIncludes: scoped(note, files: files))
        try await harness.render(note, note: "N.md")
        await harness.diagramsIdle()
        #expect(harness.number(await harness.js("return document.querySelectorAll('.diagram svg').length")) == 1)
        #expect(harness.number(await harness.js("return document.querySelectorAll('.diagram-error').length")) == 0)
        let text = await harness.js("return document.querySelector('.diagram').textContent") as? String
        #expect(text?.contains("Alice") == true && text?.contains("Assertion") != true, "\(text ?? "")")
    }

    @Test func eachEmbeddedDiagramDrawsFromTheAnswersOfItsOwnFile() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let fence = "```plantuml\n@startuml\n!include style.puml\nA -> B : x\n@enduml\n```\n"
        let one = "A/one.puml.n62diagram.md"
        let two = "B/two.puml.n62diagram.md"
        let note = "![[A/one.puml]]\n\n![[B/two.puml]]\n"
        let line = key("@startuml\n!include style.puml\nA -> B : x\n@enduml", "!include style.puml")
        harness.controller.environment = PreviewEnvironment(
            links: [
                "A/one.puml": PreviewLinkTarget(path: one), "B/two.puml": PreviewLinkTarget(path: two),
            ],
            embeddedNotes: [one: fence, two: fence],
            diagramIncludes: [
                one: [line: PreviewDiagramInclude(text: "skinparam a 1")],
                two: [line: PreviewDiagramInclude(error: "chybí v B")],
            ])
        try await harness.render(note, note: "N.md")
        await harness.diagramsIdle()
        #expect(harness.number(await harness.js("return document.querySelectorAll('.diagram svg').length")) == 1)
        #expect(harness.number(await harness.js("return document.querySelectorAll('.diagram-error').length")) == 1)
        let first = await harness.js(
            "return document.querySelectorAll('.transclusion')[0].querySelectorAll('svg').length")
        #expect(harness.number(first) == 1, "the first file has its answer")
    }

    @Test func theSameLineInTwoBlocksFailsOnlyWhereItRuns() async throws {
        let commented = "```plantuml\n@startuml\n/'\n!include missing.puml\n'/\nAlice -> Bob : hi\n@enduml\n```\n"
        let real = "```plantuml\n@startuml\n!include missing.puml\nA -> B\n@enduml\n```\n"
        for note in [commented + "\n" + real, real + "\n" + commented] {
            let harness = try await PageHarness.make()
            defer { harness.cleanup() }
            harness.controller.environment = PreviewEnvironment(diagramIncludes: scoped(note))
            try await harness.render(note, note: "N.md")
            await harness.diagramsIdle()
            // the block with the include in a comment is drawn, the block that runs it shows the message
            #expect(harness.number(await harness.js("return document.querySelectorAll('.diagram svg').length")) == 1)
            #expect(harness.number(await harness.js("return document.querySelectorAll('.diagram-error').length")) == 1)
        }
    }
}
