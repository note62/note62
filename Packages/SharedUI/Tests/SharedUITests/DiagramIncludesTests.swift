import Foundation
@_spi(Testing) import LockKit
import PreviewKit
import Testing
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
        #expect(includes["!include style.puml"]?.text == "skinparam x 1\nskinparam y 2")
    }

    @Test func aDiagramFileIncludesRelativeToItself() async throws {
        let folder = try TempFolder()
        try folder.write("lib/common.puml", "skinparam z 3")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let source = "@startuml\n!include ../lib/common.puml\nA -> B\n@enduml\n"
        let includes = await session.diagramIncludes(in: source, notePath: "docs/arch.puml")
        #expect(includes["!include ../lib/common.puml"]?.text == "skinparam z 3")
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
            let result = try #require(includes[line], Comment(rawValue: line))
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
        let result = try #require(includes["!include big.puml"])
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
        let refused = try #require(closed["!include Private/style.puml"])
        #expect(refused.text == nil && refused.error != nil, "the notes are locked")

        try await session.locks.unlock(password: "pw")
        let open = await session.diagramIncludes(in: text, notePath: "N.md")
        #expect(open["!include Private/style.puml"]?.text == "skinparam q 4")
    }
}
