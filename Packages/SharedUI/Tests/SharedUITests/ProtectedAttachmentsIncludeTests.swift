import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// A file that a PlantUML diagram of another note includes with `!include` (docs/04) is used by that note just like a
/// linked attachment is (docs/16): protecting a note that embeds it must not encrypt it in place.
@MainActor
@Suite struct ProtectedAttachmentsIncludeTests {
    /// The plan for locking `Secret.md` and the vault it was made in (the folder lives as long as the result does).
    private struct Setup {
        let plan: AttachmentProtectionPlan
        let session: VaultSession
        let folder: TempFolder
    }

    private func plan(other: String, extra: [String: String] = [:]) async throws -> Setup {
        let folder = try TempFolder()
        try folder.write("Secret.md", "# Secret\n\n![[common.puml]]\n")
        try folder.write("common.puml", "@startuml\nA -> B\n@enduml\n")
        try folder.write("Other.md", other)
        for (path, text) in extra { try folder.write(path, text) }
        let session = try await makeLockSession(folder, services: lockServices())
        return Setup(plan: await session.attachmentPlan(forLocking: ["Secret.md"]), session: session, folder: folder)
    }

    private func block(_ body: String) -> String { "# Other\n\n```plantuml\n\(body)\nX -> Y\n```\n" }

    @Test func aFileAnotherNotesDiagramIncludesIsSharedNotEncryptedInPlace() async throws {
        let setup = try await plan(other: block("!include common.puml"))
        defer { setup.session.stop() }
        let plan = setup.plan
        #expect(plan.exclusive.isEmpty)
        #expect(plan.shared == [SharedAttachment(path: "common.puml", notes: ["Other.md"])])
    }

    @Test func anIncludeInAFolderRelativeToTheNoteIsFoundToo() async throws {
        let folder = try TempFolder()
        try folder.write("Secret.md", "# Secret\n\n![[lib/common.puml]]\n")
        try folder.write("lib/common.puml", "A -> B\n")
        try folder.write("docs/Other.md", block("!include ../lib/common.puml"))
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLocking: ["Secret.md"])
        #expect(plan.shared == [SharedAttachment(path: "lib/common.puml", notes: ["docs/Other.md"])])
    }

    @Test func aFileADiagramFileEmbeddedByAnotherNoteIncludesIsShared() async throws {
        // The include of an embedded diagram file is relative to the file, as the preview reads it.
        let setup = try await plan(
            other: "# Other\n\n![[diagrams/wrapper.puml]]\n",
            extra: ["diagrams/wrapper.puml": "@startuml\n!include ../common.puml\nX -> Y\n@enduml\n"])
        defer { setup.session.stop() }
        #expect(setup.plan.exclusive.isEmpty)
        #expect(setup.plan.shared == [SharedAttachment(path: "common.puml", notes: ["Other.md"])])
    }

    @Test func aNestedIncludeCounts() async throws {
        let setup = try await plan(
            other: block("!include wrap.puml"), extra: ["wrap.puml": "!include common.puml\nC -> D\n"])
        defer { setup.session.stop() }
        #expect(setup.plan.shared == [SharedAttachment(path: "common.puml", notes: ["Other.md"])])
    }

    @Test func anIncludeInACommentDoesNotCount() async throws {
        for comment in ["' !include common.puml", "/'\n!include common.puml\n'/"] {
            let setup = try await plan(other: block(comment))
            defer { setup.session.stop() }
            #expect(setup.plan.exclusive == ["common.puml"] && setup.plan.shared.isEmpty)
        }
    }

    @Test func theLibraryAnAddressAndTextOutsideADiagramAreNotFilesOfTheVault() async throws {
        let text =
            block("!include <C4/C4_Container>\n!include https://example.com/common.puml")
            + "\nA paragraph with !include common.puml in it.\n"
        let setup = try await plan(other: text)
        defer { setup.session.stop() }
        #expect(setup.plan.exclusive == ["common.puml"] && setup.plan.shared.isEmpty)
    }

    @Test func includedFilesAreTheOnesTheResolverReads() async throws {
        let setup = try await plan(other: block("!include missing.puml\n!include common.puml"))
        let session = setup.session
        defer { session.stop() }
        let text = block("!include missing.puml\n!include common.puml\n!include <C4/C4_Context>")
        let files = AttachmentProtection.includedFiles(
            in: text, of: "Other.md", tree: session.root, vault: session.vault, session: nil)
        #expect(files.files == ["common.puml"])
        // A name that leads nowhere says nothing unknown: the list is complete.
        #expect(files.isComplete)
    }
}
