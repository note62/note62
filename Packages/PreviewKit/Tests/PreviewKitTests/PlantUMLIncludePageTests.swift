import Foundation
import Testing
import WebKit

@testable import PreviewKit

/// `!include` in a real `WKWebView`: the page draws the diagram from the text that the resolver found, and the CSP
/// stays as it is (nothing is fetched).
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct PlantUMLIncludePageTests {
    typealias Includes = [String: PreviewDiagramInclude]

    private func resolve(_ note: String, files: [String: String] = [:], path: String = "N.md") -> Includes {
        PlantUMLIncludeResolver { files[$0].map { .text($0) } ?? .notFound }.resolve(in: note, from: path)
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
        harness.controller.environment = PreviewEnvironment(diagramIncludes: resolve(note))
        try await harness.render(note, note: "N.md")
        await harness.diagramsIdle()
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
            diagramIncludes: resolve(note, files: ["style.puml": "skinparam backgroundColor #FFFF00"]))
        try await harness.render(note, note: "N.md")
        await harness.diagramsIdle()
        let before = harness.number(await harness.js("return window.note62.stats().rendered"))
        #expect(
            harness.number(await harness.js("return document.querySelectorAll('.diagram svg').length")) == 1)
        harness.controller.environment = PreviewEnvironment(
            diagramIncludes: resolve(note, files: ["style.puml": "skinparam backgroundColor #00FF00"]))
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
        harness.controller.environment = PreviewEnvironment(diagramIncludes: resolve(note))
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
}
