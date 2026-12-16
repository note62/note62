import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// Files that diagrams include (`!include`) stay where they are when a locked note is trashed or moved (docs/16): the
/// users are readable and locked notes and diagram files, readable or protected, at any depth.
extension LockedItemsRefactorTests {
    /// The vault of the fixture with a readable note that includes a protected `wrapper.puml`, which includes a protected
    /// `common.puml`, and a locked note that links `common.puml` (`cycle`: and `common.puml` includes the wrapper back).
    /// `reader: false` leaves out the readable note: only a diagram file (`plainWrapper`: a readable one) includes.
    private func includeFixture(
        cycle: Bool = false, reader: Bool = true, plainWrapper: Bool = false
    ) async throws -> (TempFolder, VaultSession) {
        let (folder, session) = try await fixture()
        let key = try session.locks.publicKey()
        func protect(_ path: String, _ text: String) throws {
            try folder.writeBytes(path, Array(try LockedFile.encrypt(Data(text.utf8), to: key)))
        }
        if reader {
            try folder.write(
                "Inbox/Reader.md", "```plantuml\n@startuml\n!include attachments/wrapper.puml\n@enduml\n```\n")
        }
        let wrapper = "@startuml\n!include common.puml\n@enduml\n"
        if plainWrapper {
            try folder.write("Inbox/attachments/wrapper.puml", wrapper)
        } else {
            try protect("Inbox/attachments/wrapper.puml.n62lock", wrapper)
        }
        try protect(
            "Inbox/attachments/common.puml.n62lock",
            cycle ? "@startuml\n!include wrapper.puml\n@enduml\n" : "@startuml\n@enduml\n")
        try protect("Inbox/Diag.md.n62lock", "![c](attachments/common.puml)\n")
        await session.reload()
        return (folder, session)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aFileThatAProtectedDiagramIncludesStaysWhenTheNoteIsTrashed(cycle: Bool) async throws {
        let (folder, session) = try await includeFixture(cycle: cycle)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let trashed = try await session.moveToTrash("Inbox/Diag.md.n62lock")
        // The readable note includes the wrapper, which includes the file: it has users, so it stays.
        #expect(trashed.others.isEmpty)
        #expect(folder.exists("Inbox/attachments/common.puml.n62lock"))
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aFileAStandaloneDiagramIncludesStaysWhenTheNoteIsTrashed(plainWrapper: Bool) async throws {
        // No note includes the wrapper: the diagram file itself (readable or protected) is the user.
        let (folder, session) = try await includeFixture(reader: false, plainWrapper: plainWrapper)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let trashed = try await session.moveToTrash("Inbox/Diag.md.n62lock")
        #expect(trashed.others.isEmpty)
        #expect(folder.exists("Inbox/attachments/common.puml.n62lock"))
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aFileAStandaloneDiagramIncludesStaysWhenTheNoteMoves(plainWrapper: Bool) async throws {
        let (folder, session) = try await includeFixture(reader: false, plainWrapper: plainWrapper)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let preview = try await session.planRefactor(.move(path: "Inbox/Diag.md.n62lock", folder: "Archive"))
        #expect(preview.plan.moves.map(\.to) == ["Archive/Diag.md.n62lock"])
        #expect(preview.plan.warnings.contains { $0.kind == .attachmentNotMoved })
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aFileThatAProtectedDiagramIncludesStaysWhenTheNoteMoves(cycle: Bool) async throws {
        let (folder, session) = try await includeFixture(cycle: cycle)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let preview = try await session.planRefactor(.move(path: "Inbox/Diag.md.n62lock", folder: "Archive"))
        #expect(preview.plan.moves.map(\.to) == ["Archive/Diag.md.n62lock"])
        #expect(preview.plan.warnings.contains { $0.kind == .attachmentNotMoved })
    }
}
