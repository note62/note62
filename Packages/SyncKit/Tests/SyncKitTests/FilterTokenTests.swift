import Foundation
import Testing

@testable import SyncKit

@Suite struct FilterTokenTests {
    let server = InMemoryRemoteServer()
    let clock = TestClock()

    /// What the filter excludes does not hold the change token (the token is tied to the filter anyway).
    @Test func aRemoteFileTheFilterExcludesDoesNotKeepTheChangeToken() async throws {
        let capabilities: SyncCapabilities = [.conditionalWrite, .changeToken]
        let phone = TestDevice("Phone", server: server, clock: clock, capabilities: capabilities)
        await phone.local.put("x.md", "excluded\n")
        await phone.local.put("a.md", "kept\n")
        try await phone.sync()
        let mac = TestDevice(
            "Mac", server: server, clock: clock, capabilities: capabilities,
            options: { $0.filter = SyncFilter(extraPatterns: ["x.md"]) })
        try await mac.sync()
        #expect(await mac.storage.state?.remoteToken != nil)
        #expect(await mac.local.text("x.md") == nil)
        #expect(await mac.local.text("a.md") == "kept\n")
    }
}
