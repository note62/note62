import AgentKit
import Foundation
import Testing

@testable import SharedUI

/// The card "Agent update available" (#813): it shows only for an older version of a preset npm agent, and the
/// registry is a forged one (no network).
@MainActor
@Suite struct AgentPanelUpdateCardTests {
    private let base = AgentPanelACPTests()

    private struct Registry: NpmRegistryClient {
        let version: String?
        func latestVersion(of package: String) async -> String? { version }
    }

    private final class Memory: ACPAgentUpdateStorage, @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: Any] = [:]
        func string(forKey key: String) -> String? { lock.withLock { values[key] as? String } }
        func double(forKey key: String) -> Double? { lock.withLock { values[key] as? Double } }
        func set(_ value: String, forKey key: String) { lock.withLock { values[key] = value } }
        func set(_ value: Double, forKey key: String) { lock.withLock { values[key] = value } }
    }

    private typealias Setup = AgentPanelACPTests.Setup

    private func run(_ exe: String, _ ver: String, _ latest: String?, _ store: Memory = .init()) async throws -> Setup {
        let setup = try await base.setup([[]], executable: exe, agentVersion: ver)
        setup.panel.updateChecker = ACPAgentUpdateChecker(registry: Registry(version: latest), storage: store)
        #expect(await base.ask(setup, "Hello"))
        return setup
    }

    @Test func showsTheCardForAnOlderPresetAgentAndRemembersTheCross() async throws {
        let storage = Memory()
        let setup = try await run("codex-acp", "2.1.0", "2.2.0", storage)
        defer { base.finish(setup) }
        #expect(await eventually { setup.panel.agentUpdate != nil })
        #expect(setup.panel.agentUpdate?.installCommand == "npm install -g @agentclientprotocol/codex-acp@latest")
        setup.panel.dismissAgentUpdate()
        #expect(setup.panel.agentUpdate == nil)

        // Another conversation with the same newest version: the card stays closed.
        let again = try await run("codex-acp", "2.1.0", "2.2.0", storage)
        defer { base.finish(again) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(again.panel.agentUpdate == nil)
    }

    @Test func noCardForTheSameVersionOrACustomAgent() async throws {
        let same = try await run("codex-acp", "2.2.0", "2.2.0")
        defer { base.finish(same) }
        let custom = try await run("fake-acp", "0.0.1", "9.0.0")
        defer { base.finish(custom) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(same.panel.agentUpdate == nil)
        #expect(custom.panel.agentUpdate == nil)
    }
}
