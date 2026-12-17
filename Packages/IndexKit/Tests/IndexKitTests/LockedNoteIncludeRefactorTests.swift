import Foundation
import Testing
import VaultKit

@testable import IndexKit

/// What stays where it is when a locked note moves: includes, links the plan cannot rewrite, what cannot be read.
/// A plan of the tests that moves an attachment, with what it was made from.
struct PlannedAttachmentMove {
    let fx: LinkFixture
    let locks: FakeLocks
    let refactor: LinkRefactor
    let plan: LinkChangePlan
}

extension LockedNoteRefactorTests {
    @Test func aFileTheMovedNoteIncludesStaysAndTheNoteIsWarned() async throws {
        let (fx, _, refactor) = try fixture(
            locked: [
                "Inbox/Secret.md": "![d](attachments/common.puml)\n```plantuml\n!include attachments/common.puml\n```\n"
            ],
            protected: ["Inbox/attachments/common.puml": "@startuml"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        // The include is relative to the note and is not rewritten: the file stays and the note is told.
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
        #expect(plan.warnings.contains { $0.kind == .attachmentNotMoved && $0.path == "Inbox/attachments/common.puml" })
        #expect(plan.warnings.contains { $0.kind == .cannotKeepLink && $0.path == "Inbox/Secret.md" })
    }

    @Test func aFileAReadableNoteIncludesStaysWhereItIs() async throws {
        let (fx, _, refactor) = try fixture(
            files: ["Inbox/Plain.md": "```plantuml\n!include attachments/shared.puml\n```\n"],
            locked: ["Inbox/Secret.md": "![d](attachments/shared.puml)\n"],
            protected: ["Inbox/attachments/shared.puml": "@startuml"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
    }

    @Test func aDiagramFileThatIncludesAnotherKeepsItInPlace() async throws {
        let (fx, _, refactor) = try fixture(
            files: ["Inbox/flow.puml": "!include attachments/common.puml\n"],
            locked: ["Inbox/Secret.md": "![c](attachments/common.puml)\n"],
            protected: ["Inbox/attachments/common.puml": "@startuml"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
    }
    @Test func aFileAProtectedDiagramIncludesStaysWhereItIs() async throws {
        let (fx, _, refactor) = try fixture(
            locked: ["Inbox/Secret.md": "![c](attachments/common.puml)\n"],
            protected: [
                "Inbox/attachments/common.puml": "@startuml",
                "Inbox/attachments/wrapper.puml": "!include common.puml\n",
            ])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        // Nobody links the protected wrapper and no note includes it, but its diagram depends on the file.
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
    }

    @Test func aLinkOverSeveralLinesCountsAsAUseOfTheAttachment() async throws {
        let (fx, _, refactor) = try fixture(
            locked: [
                "Inbox/Secret.md": "![a](attachments/shared.png)\n",
                "Inbox/Friend.md": "![shared](\nattachments/shared.png)\n",
            ],
            protected: ["Inbox/attachments/shared.png": "PNG"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        // The line-based model of the index does not list the destination of Friend, the host does.
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
    }

    @Test func aFileAStandaloneReadableDiagramIncludesStaysWhereItIs() async throws {
        let (fx, _, refactor) = try fixture(
            files: ["Inbox/attachments/wrapper.puml": "@startuml\n!include common.puml\n@enduml\n"],
            locked: ["Inbox/Secret.md": "![c](attachments/common.puml)\n"],
            protected: ["Inbox/attachments/common.puml": "@startuml"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
    }

    @Test func includesThroughProtectedFilesAreFollowedAndACycleEnds() async throws {
        let (fx, _, refactor) = try fixture(
            files: ["Inbox/Plain.md": "```plantuml\n!include attachments/wrapper.puml\n```\n"],
            locked: ["Inbox/Secret.md": "![c](attachments/common.puml)\n"],
            protected: [
                "Inbox/attachments/common.puml": "!include wrapper.puml\n",
                "Inbox/attachments/wrapper.puml": "!include common.puml\n",
            ])
        try await fx.sync()
        // The readable note includes the wrapper, which includes the file, which includes the wrapper again.
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
    }
    /// A folder next to the notes that nobody can list: a note in it may use any attachment.
    private func hideAFolder(_ fx: LinkFixture) throws -> URL {
        let hidden = URL(fileURLWithPath: fx.env.path("Hidden"))
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: hidden.path)
        return hidden
    }

    @Test(.enabled(if: getuid() != 0, "root ignores permissions"))
    func nothingGoesAlongWhenAFolderCannotBeRead() async throws {
        let (fx, _, refactor) = try fixture(
            locked: ["Inbox/Secret.md": "![a](attachments/mine.png)\n"],
            protected: ["Inbox/attachments/mine.png": "PNG"])
        try await fx.sync()
        let hidden = try hideAFolder(fx)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hidden.path) }
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
        #expect(plan.warnings.contains { $0.kind == .attachmentNotMoved })
    }

    @Test(.enabled(if: getuid() != 0, "root ignores permissions"))
    func nothingGoesAlongWithAReadableNoteWhenAFolderCannotBeRead() async throws {
        let fx = try LinkFixture(
            files: ["Inbox/Plain.md": "![a](attachments/mine.png)\n"], binary: ["Inbox/attachments/mine.png"])
        try await fx.sync()
        let hidden = try hideAFolder(fx)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hidden.path) }
        let plan = try await fx.refactor.planMove(from: "Inbox/Plain.md", to: "Archive/Plain.md")
        #expect(plan.moves.map(\.to) == ["Archive/Plain.md"])
        #expect(plan.warnings.contains { $0.kind == .attachmentNotMoved })
    }
    @Test(.enabled(if: getuid() != 0, "root ignores permissions"))
    func anUnreadableReadableDiagramFileKeepsEveryAttachmentWhereItIs() async throws {
        let (fx, _, refactor) = try fixture(
            files: ["Inbox/attachments/wrapper.puml": "@startuml\n!include common.puml\n@enduml\n"],
            locked: ["Inbox/Secret.md": "![c](attachments/common.puml)\n"],
            protected: ["Inbox/attachments/common.puml": "@startuml"])
        try await fx.sync()
        // The wrapper cannot be read now (a file still being synchronized): what it includes is not known.
        let wrapper = fx.env.path("Inbox/attachments/wrapper.puml")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: wrapper)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: wrapper) }
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
        #expect(plan.warnings.contains { $0.kind == .attachmentNotMoved })
    }
    @Test func anAttachmentWithALinkThePlanCannotRewriteStaysAndTheNoteIsWarned() async throws {
        let (fx, _, refactor) = try fixture(
            locked: ["Inbox/Secret.md": "![photo](\nassets/photo.png)\n"],
            protected: ["Inbox/assets/photo.png": "PNG"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        // The link over two lines is not rewritten, so the file must not move out from under it.
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
        #expect(plan.warnings.contains { $0.kind == .attachmentNotMoved && $0.path == "Inbox/assets/photo.png" })
        #expect(plan.warnings.contains { $0.kind == .cannotKeepLink && $0.path == "Inbox/Secret.md" })
    }

    @Test(arguments: [false, true])
    func aDiagramFileThatIncludesAnotherStaysWhereItIs(protectedWrapper: Bool) async throws {
        let wrapper = "@startuml\n!include common.puml\n@enduml\n"
        let (fx, _, refactor) = try fixture(
            files: protectedWrapper ? [:] : ["Inbox/attachments/wrapper.puml": wrapper],
            locked: ["Inbox/Secret.md": "![d](attachments/wrapper.puml)\n"],
            protected: protectedWrapper
                ? ["Inbox/attachments/wrapper.puml": wrapper, "Inbox/attachments/common.puml": "@startuml"]
                : ["Inbox/attachments/common.puml": "@startuml"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        // Its include is relative and not rewritten: neither the wrapper nor what it includes goes anywhere.
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
        #expect(
            plan.warnings.contains { $0.kind == .attachmentNotMoved && $0.path == "Inbox/attachments/wrapper.puml" })
    }

    @Test func nothingGoesAlongWhenSomethingTypedIsNotSaved() async throws {
        let (fx, _, refactor) = try fixture(
            locked: ["Inbox/Secret.md": "![a](attachments/mine.png)\n"],
            protected: ["Inbox/attachments/mine.png": "PNG"])
        try await fx.sync()
        let plan = try await refactor.planMove(
            from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock", attachmentsMayMove: false)
        #expect(plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
        #expect(plan.warnings.contains { $0.kind == .attachmentNotMoved })
    }
    /// A plan that moves `mine.png` with the locked `Secret.md`, and the places it could be stopped from outside.
    private func planWithAnAttachment() async throws -> PlannedAttachmentMove {
        let (fx, locks, refactor) = try fixture(
            files: ["Inbox/Plain.md": "No images here.\n"],
            locked: ["Inbox/Secret.md": "![a](attachments/mine.png)\n", "Inbox/Friend.md": "No links.\n"],
            protected: ["Inbox/attachments/mine.png": "PNG"])
        try await fx.sync()
        let plan = try await refactor.planMove(from: "Inbox/Secret.md.n62lock", to: "Archive/Secret.md.n62lock")
        #expect(plan.moves.map(\.to).contains("Archive/attachments/mine.png.n62lock"))
        return PlannedAttachmentMove(fx: fx, locks: locks, refactor: refactor, plan: plan)
    }

    @Test func aLinkAddedToAnotherLockedNoteSinceThePlanMakesItStale() async throws {
        let planned = try await planWithAnAttachment()
        let (fx, locks, refactor, plan) = (planned.fx, planned.locks, planned.refactor, planned.plan)
        // A synchronization brings a new version of the note that uses the attachment too.
        try locks.replace(
            "Inbox/Friend.md", with: "![b](attachments/mine.png)\n", bom: false, ifUnchangedFrom: "No links.\n")
        #expect(throws: LinkRefactorError.planChanged("Inbox/Friend.md")) { try refactor.apply(plan) }
        #expect(fx.env.exists("Inbox/attachments/mine.png.n62lock") && fx.env.exists("Inbox/Secret.md.n62lock"))
    }

    @Test func aLinkAddedToAReadableNoteSinceThePlanMakesItStale() async throws {
        let planned = try await planWithAnAttachment()
        let (fx, refactor, plan) = (planned.fx, planned.refactor, planned.plan)
        try fx.env.write("Inbox/Plain.md", "Now with ![b](attachments/mine.png)\n")
        #expect(throws: LinkRefactorError.planChanged("Inbox/Plain.md")) { try refactor.apply(plan) }
        #expect(fx.env.exists("Inbox/attachments/mine.png.n62lock") && fx.env.exists("Inbox/Secret.md.n62lock"))
    }

    @Test func aNewFileInTheVaultSinceThePlanMakesItStale() async throws {
        let planned = try await planWithAnAttachment()
        let (fx, refactor, plan) = (planned.fx, planned.refactor, planned.plan)
        try fx.env.write("Elsewhere/New.md", "![b](Inbox/attachments/mine.png)\n")
        #expect(throws: LinkRefactorError.planChanged("")) { try refactor.apply(plan) }
        #expect(fx.env.exists("Inbox/attachments/mine.png.n62lock") && fx.env.exists("Inbox/Secret.md.n62lock"))
    }

    @Test func aPlanThatNothingChangedUnderStillWorks() async throws {
        let planned = try await planWithAnAttachment()
        let (fx, refactor, plan) = (planned.fx, planned.refactor, planned.plan)
        try refactor.apply(plan)
        #expect(fx.env.exists("Archive/attachments/mine.png.n62lock"))
    }
}
