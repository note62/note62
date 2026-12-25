import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import MCPKit
import TasksKit
import Testing

@testable import Note62dKit

/// The tools for habits (#1052) as the server offers them; what the tools themselves do is tested in `MCPKit`.
struct HabitServerTests {
    private static let note = "---\nhabit: every day\n---\n\n## !record\n- 2026-01-01\n"
    /// A zone whose day differs from UTC for most of the day: "today" must be the day of this zone.
    private static let zone = TimeZone(identifier: "Pacific/Kiritimati") ?? .gmt

    private static func environment(writesPerMinute: Int = 60) async throws -> Env {
        try await Env(
            adjust: {
                $0.timeZone = zone
                $0.limits.writesPerMinute = writesPerMinute
            },
            prepare: { configuration in
                let root = URL(fileURLWithPath: configuration.vaultPath, isDirectory: true)
                try Env.write(root, "Run.md", note)
                try Env.write(root, "Private/Hidden.md", note)
                try Env.write(root, "Secret.md.n62lock", "N62LOCK 1 payload")
            })
    }

    private static func send(
        _ client: any TestClientProtocol, _ tool: String, _ arguments: JSONValue, _ secret: String
    ) async throws -> TestResponse {
        let headers: HTTPFields = [
            .contentType: "application/json", .accept: "application/json, text/event-stream",
            .authorization: "Bearer \(secret)",
        ]
        let body = rpc("tools/call", ["name": .string(tool), "arguments": arguments])
        return try await client.execute(uri: "/mcp", method: .post, headers: headers, body: body) { $0 }
    }

    private static func isError(_ response: TestResponse) -> Bool? {
        json(response)?["result"]?["isError"]?.boolValue
    }

    private static func text(_ env: Env, _ path: String) throws -> String {
        try String(contentsOf: env.root.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func aReadTokenReadsTheHabitsItMaySeeAndChangesNone() async throws {
        let env = try await Self.environment()
        try await env.run { client in
            let listed = try await Self.send(client, "list_habits", [:], readSecret)
            let items = json(listed)?["result"]?["structuredContent"]?["items"]?.arrayValue
            #expect(items?.map { $0["path"]?.stringValue } == ["Run.md"])
            for tool in ["log_habit", "unlog_habit"] {
                let refused = try await Self.send(client, tool, ["path": "Run.md"], readSecret)
                #expect(refused.status == .forbidden, "\(tool)")
            }
            for path in ["Private/Hidden.md", "Secret.md"] {
                for tool in ["get_habit", "log_habit"] {
                    let refused = try await Self.send(client, tool, ["path": .string(path)], writeSecret)
                    #expect(Self.isError(refused) == true, "\(tool) \(path)")
                }
            }
        }
        #expect(try Self.text(env, "Run.md") == Self.note)
        #expect(try Self.text(env, "Private/Hidden.md") == Self.note)
    }

    @Test func aWriteTokenChecksTodayOfTheZoneOfTheServer() async throws {
        let env = try await Self.environment()
        let before = TaskDate(Date(), in: Self.zone)?.description
        try await env.run { client in
            let logged = try await Self.send(client, "log_habit", ["path": "Run.md"], writeSecret)
            let day = json(logged)?["result"]?["structuredContent"]?["date"]?.stringValue
            // Either side of a midnight during the test.
            #expect(day == before || day == TaskDate(Date(), in: Self.zone)?.description)
            #expect(try Self.text(env, "Run.md").contains("- \(day ?? "?")\n- 2026-01-01"))
        }
    }

    @Test func theHabitToolsShareTheWriteLimitOfTheToken() async throws {
        let env = try await Self.environment(writesPerMinute: 1)
        try await env.run { client in
            let first = try await Self.send(
                client, "log_habit", ["path": "Run.md", "date": "2026-01-02"], writeSecret)
            #expect(Self.isError(first) == false)
            let second = try await Self.send(client, "create_note", ["path": "New.md", "content": "x"], writeSecret)
            #expect(Self.isError(second) == true)
        }
        #expect(!FileManager.default.fileExists(atPath: env.root.appendingPathComponent("New.md").path))
    }
}
