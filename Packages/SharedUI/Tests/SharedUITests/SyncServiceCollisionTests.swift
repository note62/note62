import Foundation
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct SyncServiceCollisionTests {
    @Test func namesThatDifferOnlyInLetterCaseAreNotShownAsSynchronized() async throws {
        let rig = try await Rig(files: ["A.md": "# A\n"])
        _ = await rig.backend.server.put("a.md", "# a\n")
        let service = rig.service()
        service.start()

        #expect(await eventually { service.lastRun != nil })
        #expect(service.collisions == [["A.md", "a.md"]])
        #expect(service.indicator == .incomplete)
        service.stop()
    }

    @Test func namesTheServerHoldsThatAreLeftOutAreShownAndNotTakenForSynchronized() async throws {
        let rig = try await Rig(listingIssues: [ListingIssue(kind: .nameNotNFC, name: "cafe\u{301}.md")])
        let service = rig.service()
        service.start()

        #expect(await eventually { service.lastRun != nil })
        #expect(service.listingIssueGroups.map(\.kind) == [.nameNotNFC])
        #expect(service.indicator == .incomplete)
        service.stop()
    }

    @Test func aForeignFileInAnEncryptedStoreIsListedButTheVaultStaysSynchronized() async throws {
        let rig = try await Rig(listingIssues: [ListingIssue(kind: .foreignName, name: "README.txt")])
        let service = rig.service()
        service.start()

        #expect(await eventually { service.indicator == .synced })
        #expect(service.listingIssueGroups.map(\.kind) == [.foreignName])
        service.stop()
    }

    @Test func anOrdinaryVaultIsStillSynchronized() async throws {
        let rig = try await Rig()
        let service = rig.service()
        service.start()

        #expect(await eventually { service.indicator == .synced })
        #expect(service.collisions.isEmpty)
        #expect(service.listingIssues.isEmpty)
        service.stop()
    }
}

@MainActor
@Suite struct SyncServiceReopenTests {
    @Test func aReopenedVaultGivesItsCurrentIgnoreRulesToTheStoppedService() async throws {
        let rig = try await Rig(enabled: false)
        let first = SyncService.shared(vault: rig.vault, services: rig.services)
        first.attach()
        first.detach()
        let reopened = try Vault.open(at: rig.folder.url, ignore: IgnoreRules(patterns: ["secret.md"]))

        let again = SyncService.shared(vault: reopened, services: rig.services)

        #expect(again === first)
        #expect(again.vault.isExcluded("secret.md", isDirectory: false))
    }

    @Test func aServiceInUseKeepsTheVaultOfItsWindows() async throws {
        let rig = try await Rig(enabled: false)
        let first = SyncService.shared(vault: rig.vault, services: rig.services)
        first.attach()
        defer { first.detach() }
        let other = try Vault.open(at: rig.folder.url, ignore: IgnoreRules(patterns: ["secret.md"]))

        let again = SyncService.shared(vault: other, services: rig.services)

        #expect(again === first)
        #expect(!again.vault.isExcluded("secret.md", isDirectory: false))
    }
}
