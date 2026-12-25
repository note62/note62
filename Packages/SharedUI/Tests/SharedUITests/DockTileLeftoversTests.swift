import Foundation
import Testing

@testable import SharedUI

@Suite struct DockTileLeftoversTests {
    @Test func theStoredValuesOfThePlugInAreRemovedOnce() {
        let scratch = TestDefaults("DockTileLeftoversTests")
        for key in DockTileLeftovers.keys { scratch.defaults.set("rose", forKey: key) }
        scratch.defaults.set("kept", forKey: "taskBadgeDock")
        #expect(DockTileLeftovers.remove(from: scratch.defaults))
        #expect(DockTileLeftovers.keys.allSatisfy { scratch.defaults.object(forKey: $0) == nil })
        #expect(scratch.defaults.string(forKey: "taskBadgeDock") == "kept")
        #expect(!DockTileLeftovers.remove(from: scratch.defaults))
    }
}
