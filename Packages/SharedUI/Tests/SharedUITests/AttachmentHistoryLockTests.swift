import Foundation
import Testing
import VaultKit

@testable import SharedUI
@testable import SyncKit

/// Locking a note forgets the saved versions of the attachments that only it uses, before they are encrypted, and is
/// refused when that cannot be done.
@MainActor
@Suite struct AttachmentHistoryLockTests {
    private func session(
        _ folder: TempFolder, _ support: TempFolder, damagedIndex: Bool = false
    ) async throws -> (VaultSession, URL) {
        let vault = try Vault.open(at: folder.url)
        let directory = VaultSupportFolders.history(applicationSupport: support.url, vaultID: vault.id)
        if damagedIndex {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("not an index".utf8).write(to: directory.appendingPathComponent("index.json"))
        }
        let session = VaultSession(
            vault: vault, watcherBackend: .polling(interval: 0.1), indexLocation: .none,
            versionHistoryDirectory: directory, dayNotifications: NotificationCenter())
        await session.start()
        return (session, directory)
    }

    @Test func savedVersionsOfAnAttachmentAreForgottenBeforeEncryption() async throws {
        let folder = try TempFolder()
        try folder.write("diagrams/a.puml", "@startuml\n@enduml\n")
        let support = try TempFolder()
        let (session, directory) = try await session(folder, support)
        defer { session.stop() }
        let history = SharedVersionHistories.history(directory: directory, deviceName: "test")
        try await history.preserve(path: "diagrams/a.puml", data: Data("readable\n".utf8), reason: .saved)
        try await session.protectHistory(ofAttachments: ["diagrams/a.puml"])
        #expect(try await history.versions(of: "diagrams/a.puml").isEmpty)
    }

    @Test func aHistoryThatCannotBeCleanedRefusesTheLocking() async throws {
        let folder = try TempFolder()
        try folder.write("diagrams/a.puml", "@startuml\n@enduml\n")
        let support = try TempFolder()
        let (session, _) = try await session(folder, support, damagedIndex: true)
        defer { session.stop() }
        await #expect(throws: NoteLockFailure.failed("the version history of the attachments cannot be cleaned")) {
            try await session.protectHistory(ofAttachments: ["diagrams/a.puml"])
        }
    }
}
