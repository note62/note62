import Foundation
@_spi(Testing) import LockKit
import PreviewKit
import Testing
import ThemeKit
import VaultKit

@testable import SharedUI

/// `!include` of files of the vault in a PlantUML diagram (docs/04): the session reads them for the preview.
@MainActor
@Suite struct DiagramIncludesTests {
    private func note(_ include: String) -> String { "```plantuml\n@startuml\n\(include)\nA -> B\n@enduml\n```\n" }

    @Test func aFileNextToTheNoteIsIncludedAndNestedIncludesFollow() async throws {
        let folder = try TempFolder()
        try folder.write("Diagrams/style.puml", "skinparam x 1\n!include colors.puml")
        try folder.write("Diagrams/colors.puml", "skinparam y 2")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let text = note("!include style.puml")
        let includes = await session.diagramIncludes(in: text, notePath: "Diagrams/Note.md")
        #expect(includes[line: "!include style.puml"]?.text == "skinparam x 1\nskinparam y 2")
    }

    @Test func aDiagramFileIncludesRelativeToItself() async throws {
        let folder = try TempFolder()
        try folder.write("lib/common.puml", "skinparam z 3")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let source = "@startuml\n!include ../lib/common.puml\nA -> B\n@enduml\n"
        // the preview of a diagram file is the file in a block, as the app hands it over
        let wrapped = DiagramFile.plantuml.previewMarkdown(for: source)
        let includes = await session.diagramIncludes(in: wrapped, notePath: "docs/arch.puml")
        #expect(includes[line: "!include ../lib/common.puml"]?.text == "skinparam z 3")
    }

    @Test func anUnclosedFenceInAQuoteDoesNotSwallowTheNextBlock() async throws {
        let folder = try TempFolder()
        try folder.write("a.puml", "A")
        try folder.write("b.puml", "B")
        let session = try await makeSession(folder)
        defer { session.stop() }
        // the quote ends the first fence; the page draws the second block, so it must get its answer
        let text = "> ```plantuml\n> !include a.puml\n\n```plantuml\n!include b.puml\n```\n"
        let includes = await session.diagramIncludes(in: text, notePath: "N.md")
        #expect(includes[line: "!include a.puml"]?.text == "A")
        #expect(includes[line: "!include b.puml"]?.text == "B")
    }

    @Test func theKeyOfABlockIsTheOneThePageComputes() async throws {
        let folder = try TempFolder()
        try folder.write("a.puml", "A")
        let session = try await makeSession(folder)
        defer { session.stop() }
        // a block in a quote and one in a list item (indented, with an empty line at its end) are the same block for
        // the page: markdown-it hands it the lines without the markers and the indentation
        let text = "> ```plantuml\n> !include a.puml\n> ```\n\n- ```plantuml\n  !include a.puml\n\n  ```\n"
        let includes = await session.diagramIncludes(in: text, notePath: "N.md")
        let key = PlantUMLIncludeResolver.answerKey(block: "!include a.puml", line: "!include a.puml")
        #expect(includes.count == 1)
        #expect(includes[key]?.text == "A")
    }

    @Test func aTextWithoutIncludesReadsNothing() async throws {
        let folder = try TempFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(await session.diagramIncludes(in: "# Note\n", notePath: "N.md").isEmpty)
    }

    @Test func missingHiddenAndOutsideFilesAreMessages() async throws {
        let folder = try TempFolder()
        try folder.write(".note62/views/secret.puml", "secret")
        try folder.write("Public.md", "text")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let lines = ["!include missing.puml", "!include ../outside.puml", "!include .note62/views/secret.puml"]
        let includes = await session.diagramIncludes(in: lines.map(note).joined(), notePath: "N.md")
        for line in lines {
            let result = try #require(includes[line: line], Comment(rawValue: line))
            #expect(result.text == nil, Comment(rawValue: line))
            #expect(result.error != nil, Comment(rawValue: line))
        }
    }

    @Test func aFileOverTheLimitIsRefused() async throws {
        let folder = try TempFolder()
        try folder.write("big.puml", String(repeating: "x", count: PlantUMLIncludeResolver.maxFileBytes + 10))
        let session = try await makeSession(folder)
        defer { session.stop() }
        let includes = await session.diagramIncludes(in: note("!include big.puml"), notePath: "N.md")
        let result = try #require(includes[line: "!include big.puml"])
        #expect(result.text == nil && result.error != nil)
    }

    @Test func aFileInALockedFolderIsReadOnlyWhileTheNotesAreUnlocked() async throws {
        let folder = try lockNotesFolder()
        try folder.write("Private/style.puml", "skinparam q 4")
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        #expect(session.locks.state == .locked)
        let text = note("!include Private/style.puml")
        let closed = await session.diagramIncludes(in: text, notePath: "N.md")
        let refused = try #require(closed[line: "!include Private/style.puml"])
        #expect(refused.text == nil && refused.error != nil, "the notes are locked")

        try await session.locks.unlock(password: "pw")
        let open = await session.diagramIncludes(in: text, notePath: "N.md")
        #expect(open[line: "!include Private/style.puml"]?.text == "skinparam q 4")
    }

    @Test func theShownPreviewFollowsTheLockStateOfTheNotes() async throws {
        let folder = try lockNotesFolder()
        try folder.write("Private/style.puml", "skinparam q 4")
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        try await session.locks.unlock(password: "pw")
        let line = "!include Private/style.puml"
        let host = PreviewHost()
        host.attach(session)
        host.show(text: note(line), path: "Public.md")
        #expect(
            await eventually {
                host.controller.environment.diagramIncludes?["Public.md"]?[line: line]?.text == "skinparam q 4"
            })
        // locked: the text that was authorised goes away, even though nothing else changed
        session.lockNotes()
        host.refreshTaskViews()
        #expect(
            await eventually { host.controller.environment.diagramIncludes?["Public.md"]?[line: line]?.error != nil })
        #expect(host.controller.environment.diagramIncludes?["Public.md"]?[line: line]?.text == nil)
        try await session.locks.unlock(password: "pw")
        host.refreshTaskViews()
        #expect(
            await eventually {
                host.controller.environment.diagramIncludes?["Public.md"]?[line: line]?.text == "skinparam q 4"
            })
    }

    @Test func aDiagramFileEmbeddedInANoteGetsItsIncludesAnswered() async throws {
        let folder = try TempFolder()
        try folder.write("Docs/seq.puml", "@startuml\n!include common.puml\nA -> B\n@enduml\n")
        try folder.write("Docs/common.puml", "skinparam e 5")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let host = PreviewHost()
        host.attach(session)
        host.updateLinks(root: session.root, note: "N.md")
        host.show(text: "![[seq.puml]]\n", path: "N.md")
        #expect(
            await eventually {
                host.controller.environment.diagramIncludes?["Docs/seq.puml.n62diagram.md"]?[
                    line: "!include common.puml"]?
                    .text
                    == "skinparam e 5"
            })
    }

    @Test func theSameLineInTwoEmbeddedFilesIsAnsweredFromEachFolder() async throws {
        let folder = try TempFolder()
        let diagram = "@startuml\n!include style.puml\nA -> B\n@enduml\n"
        try folder.write("A/one.puml", diagram)
        try folder.write("B/two.puml", diagram)
        try folder.write("A/style.puml", "skinparam a 1")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let one = "A/one.puml.n62diagram.md"
        let two = "B/two.puml.n62diagram.md"
        let embedded = [
            one: DiagramFile.plantuml.previewMarkdown(for: diagram),
            two: DiagramFile.plantuml.previewMarkdown(for: diagram),
        ]
        let answers = await session.diagramIncludeAnswers(
            text: "![[A/one.puml]]\n![[B/two.puml]]\n", path: "N.md", embedded: embedded)
        let line = "!include style.puml"
        #expect(answers?[one]?[line: line]?.text == "skinparam a 1")
        #expect(
            answers?[two]?[line: line]?.text == nil && answers?[two]?[line: line]?.error != nil, "B has no style.puml")
        #expect(answers?["N.md"]?.isEmpty == true)
    }

    @Test func anExportAnswersTheIncludesWithoutThePreviewEverBeingShown() async throws {
        let folder = try TempFolder()
        try folder.write("common.puml", "skinparam e 5")
        try folder.write("Docs/seq.puml", "@startuml\n!include common.puml\n@enduml\n")
        try folder.write("Docs/common.puml", "skinparam f 6")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let host = PreviewHost()
        host.attach(session)
        let theme = ActiveTheme(theme: .note62, appearance: .light, accent: nil, options: [:])
        let text = note("!include <C4/C4_Container>\n!include common.puml") + "\n![[seq.puml]]\n"
        let exporter = try #require(host.makeExporter(session: session, note: "N.md", text: text, theme: theme))
        let includes = try #require(exporter.controller.environment.diagramIncludes)
        #expect(includes["N.md"]?[line: "!include <C4/C4_Container>"]?.text?.contains("Person(") == true)
        #expect(includes["N.md"]?[line: "!include common.puml"]?.text == "skinparam e 5")
        #expect(includes["Docs/seq.puml.n62diagram.md"]?[line: "!include common.puml"]?.text == "skinparam f 6")
    }
}

extension Dictionary where Key == String, Value == PreviewDiagramInclude {
    /// The answer for `line`, whichever block it is in.
    subscript(line line: String) -> PreviewDiagramInclude? {
        first { $0.key.hasSuffix("\0" + line) }?.value
    }
}
