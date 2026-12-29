import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import MCPKit
import Testing
import VaultKit

@testable import Note62dKit

/// `move_folder` of the server takes the marks of the journals along (ADR 0015).
struct JournalMoveServerTests {
    @Test func aJournalBelowAMovedFolderStaysAJournal() async throws {
        let env = try await Env()
        try Env.write(env.root, "Trips/Norway/2026-12-18.md", "- [ ] Entry task @2026-12-18\n")
        let store = JournalStore(vault: env.server.services[0].vault)
        try store.create(JournalSettings(path: "Trips/Norway", agents: true), forbidding: [])
        try await env.run { client in
            var headers: HTTPFields = [
                .contentType: "application/json", .accept: "application/json, text/event-stream",
            ]
            headers[.authorization] = "Bearer \(writeSecret)"
            let message = rpc(
                "tools/call", ["name": "move_folder", "arguments": ["from": "Trips", "to": "Travel"]])
            let result = try await client.execute(uri: "/mcp", method: .post, headers: headers, body: message) {
                json($0)?["result"]
            }
            #expect(result?["isError"]?.boolValue != true)
            #expect(FileManager.default.fileExists(atPath: env.root.appendingPathComponent("Travel/Norway").path))
            #expect(store.marks().journals == [JournalSettings(path: "Travel/Norway", agents: true)])
            try await env.server.synchronize()
            try await client.execute(uri: "/ical/\(feedSecret)/tasks.ics", method: .get) { response in
                #expect(body(response).contains("SUMMARY:"))
                #expect(!body(response).contains("Entry task"))
            }
        }
    }
}
