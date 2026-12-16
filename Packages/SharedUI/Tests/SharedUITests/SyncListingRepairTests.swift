import Foundation
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// "Replace the remote version with the local one" for a name the server stores in another Unicode form (issue 304).
@MainActor
@Suite struct SyncListingRepairTests {
    private let issue = ListingIssue(kind: .nameNotNFC, name: "Cafe\u{301}.md")

    @Test func theRemoteNameIsRemovedWhenTheVaultHasTheFile() async throws {
        let rig = try await Rig(files: ["Caf\u{E9}.md": "# Local\n"], listingIssues: [issue])
        let service = rig.service()
        service.start()
        #expect(await eventually { service.lastRun != nil && !service.listingIssues.isEmpty })
        #expect(service.canReplaceRemoteVersion(named: issue.name))

        try await service.replaceRemoteVersion(named: issue.name)

        #expect(await rig.backend.server.removedRawNames == [issue.name])
        #expect(await eventually { service.listingIssues.isEmpty })
        #expect(service.listingIssueGroups.isEmpty)
        service.stop()
    }

    @Test func nothingIsDeletedWithoutALocalFile() async throws {
        let rig = try await Rig(files: ["Other.md": "# Other\n"], listingIssues: [issue])
        let service = rig.service()
        service.start()
        #expect(await eventually { service.lastRun != nil && !service.listingIssues.isEmpty })

        await #expect(throws: ListingRepairProblem.noLocalFile) {
            try await service.replaceRemoteVersion(named: issue.name)
        }
        #expect(await rig.backend.server.removedRawNames.isEmpty)
        #expect(service.listingIssues == [issue])
        service.stop()
    }

    @Test func onlyANameInAnotherUnicodeFormCanBeReplaced() async throws {
        let foreign = ListingIssue(kind: .foreignName, name: "README.txt")
        let rig = try await Rig(files: ["README.txt": "x\n"], listingIssues: [foreign])
        let service = rig.service()
        service.start()
        #expect(await eventually { service.lastRun != nil && !service.listingIssues.isEmpty })
        #expect(!service.canReplaceRemoteVersion(named: foreign.name))

        await #expect(throws: ListingRepairProblem.notRepairable) {
            try await service.replaceRemoteVersion(named: foreign.name)
        }
        await #expect(throws: ListingRepairProblem.notRepairable) {
            try await service.replaceRemoteVersion(named: "unknown.md")
        }
        #expect(await rig.backend.server.removedRawNames.isEmpty)
        service.stop()
    }

    @Test func withTheSynchronizationOffNothingIsTouched() async throws {
        let rig = try await Rig(enabled: false, files: ["Caf\u{E9}.md": "# Local\n"], listingIssues: [issue])
        let service = rig.service()
        await #expect(throws: ListingRepairProblem.synchronizationOff) {
            try await service.replaceRemoteVersion(named: issue.name)
        }
        #expect(await rig.backend.server.removedRawNames.isEmpty)
    }
}
