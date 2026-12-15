import Foundation
import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// A file that a PlantUML diagram of the protected note itself includes with `!include` is protected with the note
/// (docs/16), found by the resolver of the preview: nested includes and the lookup from the root of the vault too.
@MainActor
@Suite struct ProtectedIncludePlanTests {
    private let includeMarker = "include-marker-7731"

    private func folder(other: String? = nil) throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write(
            "docs/Secret.md", "# Secret\n\n\(secret)\n\n```plantuml\n!include parts/head.puml\nA -> B\n```\n")
        try folder.write("docs/parts/head.puml", "' \(includeMarker)\n!include shared/common.puml\n")
        try folder.write("shared/common.puml", "' \(includeMarker)-nested\nC -> D\n")
        if let other { try folder.write("Other.md", other) }
        return folder
    }

    private func start(_ folder: TempFolder) async throws -> VaultSession {
        let session = try await makeLockSession(folder, services: lockServices())
        session.lockDeviceID = "mac-test"
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        await session.reload()  // the plan reads the tree: it must hold every file
        return session
    }

    @Test func theFilesTheResolverReadsArePlannedAsAttachmentsOfTheNote() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLocking: ["docs/Secret.md"])
        // The nested include is looked for in the folder of the including file first, then from the root.
        #expect(plan.exclusive == ["docs/parts/head.puml", "shared/common.puml"])
        #expect(plan.included == ["docs/parts/head.puml", "shared/common.puml"])
        #expect(plan.shared.isEmpty)
    }

    @Test func theIncludedFilesAreEncryptedWithTheNoteAndDecryptedAgain() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        let report = try await session.lockNote("docs/Secret.md")
        #expect(report.protected.sorted() == ["docs/parts/head.puml.n62lock", "shared/common.puml.n62lock"])
        #expect(!folder.exists("docs/parts/head.puml") && !folder.exists("shared/common.puml"))
        #expect(filesContaining(includeMarker, below: folder.url).isEmpty)

        try await session.locks.unlock(password: "pw")
        await session.reload()  // the locked note sits in a folder: the tree must hold its twin
        let released = try await session.unlockNotePermanently("docs/Secret.md.n62lock")
        #expect(released.released.sorted() == ["docs/parts/head.puml", "shared/common.puml"])
        #expect(folder.exists("docs/parts/head.puml") && folder.exists("shared/common.puml"))
        #expect(!folder.exists("shared/common.puml.n62lock"))
    }

    @Test func aFileAnotherNoteIncludesStaysReadableAndIsNotCopied() async throws {
        let folder = try folder(other: "# Other\n\n```plantuml\n!include shared/common.puml\nX -> Y\n```\n")
        let session = try await start(folder)
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLocking: ["docs/Secret.md"])
        #expect(plan.exclusive == ["docs/parts/head.puml"])
        #expect(plan.shared == [SharedAttachment(path: "shared/common.puml", notes: ["Other.md"])])

        let report = try await session.lockNote("docs/Secret.md", sharedAttachments: .copy)
        #expect(report.protected == ["docs/parts/head.puml.n62lock"])
        #expect(report.copies.isEmpty)
        #expect(report.keptReadable == ["shared/common.puml"])
        // The other note still draws its diagram.
        #expect(folder.exists("shared/common.puml") && !folder.exists("shared/common-2.puml.n62lock"))
    }

    @Test func anIncludedNoteIsNotAnAttachment() async throws {
        let folder = try folder()
        try folder.write("docs/Secret.md", "# Secret\n\n```plantuml\n!include Other.md\nA -> B\n```\n")
        try folder.write("Other.md", "A -> B\n")
        let session = try await start(folder)
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLocking: ["docs/Secret.md"])
        #expect(plan.isEmpty)
    }

    @Test func anIncludeAddedAfterThePlanIsNotCovered() async throws {
        let folder = try folder()
        let session = try await start(folder)
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLocking: ["docs/Secret.md"])
        let vault = session.vault
        #expect(AttachmentProtection.note("docs/Secret.md", isCoveredBy: plan, vault: vault, tree: session.root))
        try folder.write("lib.puml", "E -> F\n")
        try folder.write(
            "docs/Secret.md", "# Secret\n\n```plantuml\n!include parts/head.puml\n!include lib.puml\n```\n")
        guard case .success(let tree) = VaultSession.scanInventory(vault) else {
            Issue.record("the vault cannot be scanned")
            return
        }
        #expect(!AttachmentProtection.note("docs/Secret.md", isCoveredBy: plan, vault: vault, tree: tree))
    }

    @Test func anIncludeSpelledInAnotherCaseIsFound() async throws {
        let folder = try folder()
        try folder.write("docs/Secret.md", "# Secret\n\n```plantuml\n!include shared/COMMON.puml\nA -> B\n```\n")
        let session = try await start(folder)
        defer { session.stop() }
        // Only where the volume does not tell the cases apart does the include read the file.
        guard FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("shared/COMMON.puml").path)
        else { return }
        let plan = await session.attachmentPlan(forLocking: ["docs/Secret.md"])
        #expect(plan.exclusive == ["shared/common.puml"])
        #expect(plan.included == ["shared/common.puml"])
    }

    @Test func aLinkedSharedFileThatIsIncludedAfterThePlanIsNotCovered() async throws {
        let folder = try folder(other: "# Other\n\n[c](shared/common.puml)\n")
        try folder.write("docs/Secret.md", "# Secret\n\n[c](../shared/common.puml)\n")
        let session = try await start(folder)
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLocking: ["docs/Secret.md"])
        #expect(plan.shared == [SharedAttachment(path: "shared/common.puml", notes: ["Other.md"])])
        #expect(plan.included.isEmpty)
        let vault = session.vault
        #expect(AttachmentProtection.note("docs/Secret.md", isCoveredBy: plan, vault: vault, tree: session.root))
        // The copy would redirect the link only, and the new include would keep reading the readable original.
        try folder.write(
            "docs/Secret.md",
            "# Secret\n\n[c](../shared/common.puml)\n\n```plantuml\n!include shared/common.puml\n```\n")
        #expect(!AttachmentProtection.note("docs/Secret.md", isCoveredBy: plan, vault: vault, tree: session.root))
    }

    /// A lock interrupted after the journal was written is carried out by the recovery: the shared include the plan
    /// knew stays covered, a file included after the plan does not.
    @Test func theRecoveryKnowsWhichFilesThePlanIncluded() async throws {
        let folder = try folder(other: "# Other\n\n```plantuml\n!include shared/common.puml\nX -> Y\n```\n")
        let session = try await start(folder)
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLocking: ["docs/Secret.md"])
        #expect(plan.included == ["docs/parts/head.puml", "shared/common.puml"])
        let note = LockJournalRecord.Item(from: "docs/Secret.md", to: "docs/Secret.md.n62lock")
        let head = LockJournalRecord.Item(
            from: "docs/parts/head.puml", to: "docs/parts/head.puml.n62lock", isAttachment: true)
        let records = try VaultSession.beginTransitions(
            session.lockJournal, .lock, [note, head], vault: session.vault, device: "mac-test",
            covered: plan.links, included: plan.included)
        let marks = session.lockJournal.pending()
        let mark = try #require(marks.first { $0.record.id == records.first?.id })
        let coverage = { VaultSession.lockCoverage(of: note, mark: mark, operation: marks, vault: session.vault) }
        #expect(coverage() == .covered)
        try folder.write("shared/extra.puml", "E -> F\n")
        try folder.write(
            "docs/Secret.md",
            "# Secret\n\n```plantuml\n!include parts/head.puml\n!include shared/extra.puml\n```\n")
        await session.reload()
        #expect(coverage() == .uncovered)
    }
}
