import Foundation
import Testing

@testable import VaultKit

@Suite struct DiagramFileTests {
    @Test(arguments: [
        ("flow.mermaid", DiagramFile.mermaid), ("flow.mmd", .mermaid), ("flow.puml", .plantuml),
        ("flow.plantuml", .plantuml), ("Flow.PUML", .plantuml), ("Flow.Mermaid", .mermaid),
        ("folder/sub/seq.mmd", .mermaid), ("a.b.puml", .plantuml),
    ])
    func recognizesTheExtensions(name: String, language: DiagramFile) {
        #expect(DiagramFile(fileName: name) == language)
        #expect(DiagramFile.isDiagram(name))
    }

    @Test(arguments: [
        "note.md", "image.png", "flow", "flow.puml.n62lock", "flow.pumlx", ".puml", "dir/.mmd", "flow.", "",
    ])
    func otherFilesAreNotDiagrams(name: String) {
        #expect(DiagramFile(fileName: name) == nil)
        #expect(!DiagramFile.isDiagram(name))
    }

    @Test func everyExtensionIsLowercaseAndBelongsToOneLanguage() {
        let all = DiagramFile.allCases.flatMap(\.fileExtensions)
        #expect(all.count == Set(all).count)
        #expect(all.allSatisfy { $0 == $0.lowercased() })
        #expect(DiagramFile.allExtensions == Set(all))
        for language in DiagramFile.allCases { #expect(language.fileExtensions.contains(language.defaultExtension)) }
    }

    @Test func previewMarkdownWrapsTheSourceInOneBlock() {
        let text = DiagramFile.mermaid.previewMarkdown(for: "graph TD\n  A --> B")
        #expect(text == "```mermaid\ngraph TD\n  A --> B\n```\n")
        #expect(
            DiagramFile.plantuml.previewMarkdown(for: "@startuml\n@enduml\n")
                == "```plantuml\n@startuml\n@enduml\n```\n")
    }

    @Test func previewMarkdownKeepsAnEmptySourceAnEmptyBlock() {
        #expect(DiagramFile.plantuml.previewMarkdown(for: "") == "```plantuml\n```\n")
    }

    @Test func aRunOfBackticksInTheSourceCannotEndTheBlock() {
        let text = DiagramFile.mermaid.previewMarkdown(for: "A --> B\n```\nC --> D\n````")
        #expect(text.hasPrefix("`````mermaid\n"))
        #expect(text.hasSuffix("\n`````\n"))
    }

    @Test func aSourceThatStartsWithFrontmatterStaysInsideTheBlock() {
        let text = DiagramFile.mermaid.previewMarkdown(for: "---\ntitle: T\n---\ngraph TD\n")
        #expect(text.hasPrefix("```mermaid\n---\n"))
    }
}
