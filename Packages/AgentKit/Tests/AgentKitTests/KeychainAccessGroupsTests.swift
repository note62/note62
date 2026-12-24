import Testing

@testable import AgentKit

@Suite struct KeychainAccessGroupsTests {
    @Test func aGroupNeedsATeamPrefixAndTheEntitlement() {
        let group = "TEAM.com.note62.app"
        #expect(KeychainAccessGroups.available(group, probe: { _ in -25300 }) == group)
        #expect(KeychainAccessGroups.available(group, probe: { _ in -34018 }) == nil)
        // An unsigned build fills in no prefix.
        #expect(KeychainAccessGroups.available("com.note62.app", probe: { _ in 0 }) == nil)
        #expect(KeychainAccessGroups.available(nil, probe: { _ in 0 }) == nil)
    }
}
