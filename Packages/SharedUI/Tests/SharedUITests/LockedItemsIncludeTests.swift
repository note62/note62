import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// Files that diagrams include (`!include`) stay where they are when a locked note is trashed or moved (docs/16): the
/// users are readable and locked notes and diagram files, readable or protected, at any depth.
extension LockedItemsRefactorTests {
    /// A readable note includes the wrapper (`attachments/wrapper.inc`: no diagram file by its name), which includes
    /// the protected `common.puml` that a locked note links. `damage` makes the wrapper something that cannot be read
    /// as a whole: the include list behind it is not known.
    private func damagedWrapperFixture(damage: String) async throws -> (TempFolder, VaultSession) {
        let (folder, session) = try await fixture()
        let key = try session.locks.publicKey()
        try folder.write("Inbox/Reader.md", "```plantuml\n@startuml\n!include attachments/wrapper.inc\n@enduml\n```\n")
        if damage == "tooLarge" {
            let padding = String(repeating: "' padding\n", count: 30_000)
            try folder.write("Inbox/attachments/wrapper.inc", "!include common.puml\n" + padding)
        } else {
            try folder.write("Inbox/attachments/wrapper.inc", "!include common.puml\n")
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o000],
                ofItemAtPath: folder.url.appendingPathComponent("Inbox/attachments/wrapper.inc").path)
        }
        let common = Array(try LockedFile.encrypt(Data("@startuml\n@enduml\n".utf8), to: key))
        try folder.writeBytes("Inbox/attachments/common.puml.n62lock", common)
        let diag = Array(try LockedFile.encrypt(Data("![c](attachments/common.puml)\n".utf8), to: key))
        try folder.writeBytes("Inbox/Diag.md.n62lock", diag)
        await session.reload()
        return (folder, session)
    }

    private func restore(_ folder: TempFolder) {
        let wrapper = folder.url.appendingPathComponent("Inbox/attachments/wrapper.inc").path
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: wrapper)
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["unreadable", "tooLarge"])
    func aFileTheIncludeListOfWhichIsNotKnownStaysWhenTheNoteIsTrashed(damage: String) async throws {
        let (folder, session) = try await damagedWrapperFixture(damage: damage)
        defer {
            restore(folder)
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let trashed = try await session.moveToTrash("Inbox/Diag.md.n62lock")
        // What the wrapper includes is not known: `common.puml` may be one of it.
        #expect(trashed.others.isEmpty)
        #expect(folder.exists("Inbox/attachments/common.puml.n62lock"))
    }

    @Test(.timeLimit(.minutes(1)), arguments: ["unreadable", "tooLarge"])
    func aFileTheIncludeListOfWhichIsNotKnownStaysWhenTheNoteMoves(damage: String) async throws {
        let (folder, session) = try await damagedWrapperFixture(damage: damage)
        defer {
            restore(folder)
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let preview = try await session.planRefactor(.move(path: "Inbox/Diag.md.n62lock", folder: "Archive"))
        #expect(preview.plan.moves.map(\.to) == ["Archive/Diag.md.n62lock"])
    }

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
