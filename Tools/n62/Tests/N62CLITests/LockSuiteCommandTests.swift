import Foundation
@_spi(Testing) import LockKit
import Testing

@testable import N62CLI

extension LockCommandTests {
    @Test(.enabled(if: LockKeySuite.hybrid.isSupportedHere))
    func aHybridPairOnASystemWithoutXWingIsRefusedBeforeAnythingHappens() async throws {
        let first = await n62(["lock", workspace.path("Tajne/Hesla.md")], variables: password)
        #expect(first.code == 0, "\(first.err)")
        let locked = try workspace.read("Tajne/Hesla.md.n62lock")
        try workspace.write("Tajne/Druha.md", "druha poznamka\n")

        await LockTesting.$hybridUnavailable.withValue(true) {
            let unlock = await n62(
                ["unlock", workspace.path("Tajne/Hesla.md.n62lock")], secrets: [secret], interactive: true)
            #expect(unlock.code != 0)
            #expect(unlock.prompts.isEmpty, "no password is asked for")
            let lock = await n62(["lock", workspace.path("Tajne/Druha.md")], secrets: [secret], interactive: true)
            #expect(lock.code != 0)
            #expect(lock.prompts.isEmpty)
        }
        #expect(try workspace.read("Tajne/Hesla.md.n62lock") == locked)
        #expect(!workspace.exists("Tajne/Hesla.md"))
        #expect(try workspace.read("Tajne/Druha.md") == "druha poznamka\n")
        #expect(!workspace.exists("Tajne/Druha.md.n62lock"))
    }
}
