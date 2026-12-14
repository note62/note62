import Foundation
import Testing
import VaultKit

@testable import IndexKit
@testable import MarkdownKit

/// Links to diagram sources (`.mermaid`, `.mmd`, `.puml`, `.plantuml`) are links to files (docs/05).
struct DiagramLinkTests {
    @Test func theExtensionsOfMarkdownKitAreTheOnesOfVaultKit() {
        #expect(Link.diagramExtensions == DiagramFile.allExtensions)
    }

    @Test(arguments: ["flow.mermaid", "flow.plantuml", "flow.puml", "flow.mmd"])
    func aLinkToADiagramPointsToAFileNotToANote(name: String) {
        let document = MarkdownDocument("![[\(name)]] [[\(name)]]")
        let parsed = document.links.compactMap(ParsedLink.init(_:))
        #expect(parsed.count == 2)
        #expect(parsed.allSatisfy { !$0.pointsToNote })
    }

    @Test func aRenamedDiagramKeepsItsLinksAndTheirKind() async throws {
        let fx = try LinkFixture(
            files: [
                "Docs/flow.mermaid": "flowchart TD\n  A --> B\n",
                "Docs/seq.plantuml": "@startuml\n@enduml\n",
                "N.md": "![[flow.mermaid]] and [[flow.mermaid|the flow]] and ![[seq.plantuml]]\n",
                "Other.md": "[flow](Docs/flow.mermaid)\n",
            ])
        try await fx.sync()
        #expect(try await fx.brokenLinks().isEmpty)
        let plan = try await fx.refactor.planRename("Docs/flow.mermaid", to: "tok.mermaid")
        #expect(plan.moves.map(\.to) == ["Docs/tok.mermaid"])
        try await fx.perform(plan)
        #expect(
            try fx.text("N.md") == "![[tok.mermaid]] and [[tok.mermaid|the flow]] and ![[seq.plantuml]]\n")
        #expect(try fx.text("Other.md") == "[flow](Docs/tok.mermaid)\n")
        #expect(try await fx.brokenLinks().isEmpty)
    }

    @Test func aMovedDiagramKeepsItsLinks() async throws {
        let fx = try LinkFixture(
            files: [
                "Docs/seq.plantuml": "@startuml\n@enduml\n",
                "N.md": "![[seq.plantuml]]\n",
                "Other.md": "[s](Docs/seq.plantuml)\n",
            ])
        try await fx.sync()
        let plan = try await fx.refactor.planMove(from: "Docs/seq.plantuml", to: "Archive/seq.plantuml")
        try await fx.perform(plan)
        #expect(try fx.text("N.md") == "![[seq.plantuml]]\n")
        #expect(try fx.text("Other.md") == "[s](Archive/seq.plantuml)\n")
        #expect(try await fx.brokenLinks().isEmpty)
    }

    @Test func aDiagramCannotBeRenamedIntoANote() async throws {
        let fx = try LinkFixture(files: ["flow.puml": "@startuml\n@enduml\n"])
        try await fx.sync()
        await #expect(throws: (any Error).self) {
            try await fx.refactor.planMove(from: "flow.puml", to: "flow.md")
        }
    }
}
