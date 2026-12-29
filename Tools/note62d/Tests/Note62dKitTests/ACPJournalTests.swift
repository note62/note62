import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing
import VaultKit

@testable import Note62dKit

/// The agent on the server and the journals closed to agents (ADR 0015), and the calendar feed without their tasks.
struct ACPJournalTests {
    private static let entry = "Trip/2026-12-29.md"

    private func server(agents: Bool = false) async throws -> (env: Env, store: JournalStore) {
        let env = try await Env.withAgent()
        try Env.write(env.root, Self.entry, "- [ ] Entry task @2026-12-18\n")
        try Env.write(env.root, "Trip/attachments/list.csv", "a,b\n")
        let store = JournalStore(vault: env.server.services[0].vault)
        try store.create(JournalSettings(path: "Trip", agents: agents), forbidding: [])
        return (env, store)
    }

    private func copy(_ env: Env) throws -> ACPWorkingCopy {
        let policy = try ACPViewPolicy(vault: env.server.services[0].vault, serverExclusions: [])
        return try ACPWorkingCopy(policy: policy, limits: env.server.configuration.acp, workDirectory: env.workFolder)
    }

    private func apply(_ copy: ACPWorkingCopy, _ env: Env) async -> ACPSyncReport {
        await ACPWriteBack(
            service: env.server.services[0], tokenName: "agent-writer", agentName: "agent",
            limits: env.server.configuration.acp, log: { _ in }
        ).apply(copy, final: true)
    }

    @Test func aClosedJournalIsNotInTheWorkingCopyAndTakesNothingFromIt() async throws {
        let (env, _) = try await server()
        let copy = try copy(env)
        #expect(copy.scan().files.keys.contains("Plán.md"))
        #expect(!copy.scan().files.keys.contains { $0.hasPrefix("Trip") })
        let folder = copy.workspace.appendingPathComponent("Trip")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("from the agent\n".utf8).write(to: folder.appendingPathComponent("New.md"))
        #expect(await apply(copy, env).written == 0)
        #expect(!FileManager.default.fileExists(atPath: env.root.appendingPathComponent("Trip/New.md").path))
    }

    @Test func aJournalClosedWhileTheAgentRunsTakesNoChange() async throws {
        let (env, store) = try await server(agents: true)
        let copy = try copy(env)
        #expect(copy.scan().files.keys.contains(Self.entry))
        try store.save(JournalSettings(path: "Trip", agents: false))
        try Data("from the agent\n".utf8).write(to: copy.url(of: Self.entry))
        #expect(await apply(copy, env).written == 0)
        let text = try String(contentsOf: env.root.appendingPathComponent(Self.entry), encoding: .utf8)
        #expect(text.contains("Entry task"))
    }

    @Test func noAgentStartsWhileAMarkCannotBeRead() async throws {
        let (env, _) = try await server()
        try Env.write(env.root, ".note62/journals/damaged.json", "damaged")
        #expect(throws: (any Error).self) { try copy(env) }
    }

    @Test func theCalendarFeedHasNoTasksOfAJournalOpenToAgents() async throws {
        let env = try await Env()
        try Env.write(env.root, Self.entry, "- [ ] Entry task @2026-12-18\n")
        try JournalStore(vault: env.server.services[0].vault)
            .create(JournalSettings(path: "Trip", agents: true), forbidding: [])
        try await env.server.synchronize()
        try await env.run { client in
            try await client.execute(uri: "/ical/\(feedSecret)/tasks.ics", method: .get) { response in
                #expect(body(response).contains("SUMMARY:"))
                #expect(!body(response).contains("Entry task"))
            }
        }
    }
}
