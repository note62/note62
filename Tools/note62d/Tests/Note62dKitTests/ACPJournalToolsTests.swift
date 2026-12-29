import Foundation
import MCPKit
import Testing
import VaultKit

@testable import Note62dKit

/// The write tools of the server's agent and the journals closed to agents (ADR 0015), through a session as it runs.
@Suite("Write tools of the server's agent and closed journals", .serialized)
struct ACPJournalToolsTests {
    /// What closes the journal `Trip` to agents.
    enum Closing: CaseIterable, Sendable {
        case notOpen, protected, damagedMark

        func close(_ env: Env, _ store: JournalStore) throws {
            switch self {
            case .notOpen: try store.save(JournalSettings(path: "Trip", agents: false))
            case .protected:
                try Env.write(
                    env.root, ".note62/locked-folders/trip.json", #"{"version":1,"path":"Trip"}"#)
            case .damagedMark: try Env.write(env.root, ".note62/journals/damaged.json", "damaged")
            }
        }

        func open(_ env: Env, _ store: JournalStore) throws {
            switch self {
            case .notOpen: try store.save(JournalSettings(path: "Trip", agents: true))
            case .protected: try remove(env, ".note62/locked-folders/trip.json")
            case .damagedMark: try remove(env, ".note62/journals/damaged.json")
            }
        }

        private func remove(_ env: Env, _ path: String) throws {
            try FileManager.default.removeItem(at: env.root.appendingPathComponent(path))
        }
    }

    private typealias Call = (tool: String, arguments: [String: JSONValue])

    private static let entry = "Trip/2026-12-29.md"
    /// Stand for the version of the entry and for the newest one in its history when the call is made.
    private static let version: JSONValue = "$version"
    private static let saved: JSONValue = "$saved"

    /// Every way a tool changes something in the journal, into it or out of it. In this order all of them succeed while
    /// the journal is open, so a refusal is not due to a wrong argument.
    private static let calls: [Call] = {
        let entry = JSONValue.string(ACPJournalToolsTests.entry)
        let data = JSONValue.string(Data("data".utf8).base64EncodedString())
        return [
            ("complete_task", ["path": entry, "line": 8, "expected_text": "Pack"]),
            ("update_task", ["path": entry, "line": 9, "expected_text": "Call", "state": "in-progress"]),
            ("append_to_note", ["path": entry, "text": "more"]),
            ("edit_note", ["path": entry, "old_text": "needle", "new_text": "pin"]),
            ("insert_into_note", ["path": entry, "text": "inserted", "where": "start"]),
            ("set_properties", ["path": entry, "set": ["mood": "good"]]),
            ("add_tag", ["path": entry, "tag": "two"]),
            ("remove_tag", ["path": entry, "tag": "two"]),
            ("add_task", ["path": entry, "text": "New task"]),
            ("log_habit", ["path": entry]),
            ("unlog_habit", ["path": entry]),
            ("write_note", ["path": entry, "content": "whole", "version": version]),
            ("restore_version", ["path": entry, "version": saved]),
            ("create_note", ["path": "Trip/New.md", "content": "new"]),
            ("write_attachment", ["name": "a.png", "data_base64": data, "note": entry]),
            ("move_note", ["from": "Trip/New.md", "to": "Out.md"]),
            ("move_note", ["from": "In.md", "to": "Trip/In.md"]),
            ("delete_note", ["path": "Trip/2026-12-30.md"]),
            ("restore_from_trash", ["path": ".trash/Trip/Old.md"]),
            ("move_file", ["from": "Trip/attachments/list.csv", "to": "list.csv"]),
            ("move_file", ["from": "in.csv", "to": "Trip/attachments/in.csv"]),
            ("delete_file", ["path": "Trip/attachments/other.csv"]),
            ("create_folder", ["path": "Trip/Sub"]),
            ("move_folder", ["from": "Trip/Deep", "to": "Deep"]),
            ("move_folder", ["from": "Folder", "to": "Trip/Folder"]),
            ("delete_folder", ["path": "Trip/Folder"]),
            ("move_folder", ["from": "Trip", "to": "Moved"]),
            ("move_folder", ["from": "Moved", "to": "Trip"]),
            ("delete_folder", ["path": "Trip"]),
        ]
    }()

    /// Calls that name nothing in the journal but could reach into it.
    private static let callsAround: [Call] = [
        ("rename_tag", ["from": "old", "to": "new"]),
        ("move_note", ["from": "Linked.md", "to": "Renamed.md"]),
        ("list_trash", [:]),
        ("empty_trash", ["confirm": true]),
    ]

    private static func server(record: URL) async throws -> (env: Env, store: JournalStore) {
        let env = try await ACPSessionToolsTests.server(record: record)
        let files = [
            entry: "---\nhabit: every day\n---\n# Entry\n\nneedle #old [[Linked]]\n\n- [ ] Pack\n- [ ] Call\n",
            "Trip/2026-12-30.md": "next #old\n", "Trip/Deep/Note.md": "deep\n",
            "Trip/attachments/list.csv": "a,b\n", "Trip/attachments/other.csv": "c,d\n",
            ".trash/Trip/Old.md": "old\n", "In.md": "in\n", "in.csv": "e,f\n", "Folder/Note.md": "folder\n",
            "Linked.md": "linked #old\n",
        ]
        for (path, text) in files { try Env.write(env.root, path, text) }
        let store = JournalStore(vault: env.server.services[0].vault)
        try store.create(JournalSettings(path: "Trip", agents: true), forbidding: [])
        return (env, store)
    }

    /// Everything in the vault with the marks of journals and protected folders, without the other metadata (history,
    /// logs) and the records of the trash, which reading it writes. A folder has no data.
    private static func contents(_ root: URL, below prefix: String = "") throws -> [String: Data?] {
        var result: [String: Data?] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) where path.hasPrefix(prefix) {
            let isMark = path.hasPrefix(".note62/journals") || path.hasPrefix(".note62/locked-folders")
            guard isMark || !path.hasPrefix(".note62"), !path.hasPrefix(".trash/.") else { continue }
            var isFolder: ObjCBool = false
            let url = root.appendingPathComponent(path)
            _ = FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
            result.updateValue(isFolder.boolValue ? nil : try Data(contentsOf: url), forKey: path)
        }
        return result
    }

    /// What a tool answered, as an object.
    private static func result(_ reply: String) -> JSONValue? {
        JSONValue.parse(Data(reply.utf8))?["result"]?["structuredContent"]
    }

    private static func use(_ given: ACPSessionToolsTests.Given, _ call: Call) async throws -> String {
        try await ACPSessionToolsTests.call(given, ACPSessionToolsTests.tool(call.tool, call.arguments)).1
    }

    /// `call` with the version and the saved version the entry has now, when an agent can learn them.
    private static func filled(_ call: Call, _ given: ACPSessionToolsTests.Given) async throws -> Call {
        var call = call
        if call.arguments["version"] == version {
            let reply = try await use(given, ("read_note", ["path": .string(entry)]))
            call.arguments["version"] = .string(result(reply)?["version"]?.stringValue ?? "unknown")
        } else if call.arguments["version"] == saved {
            let reply = try await use(given, ("list_versions", ["path": .string(entry)]))
            let newest = result(reply)?["items"]?.arrayValue?.first
            call.arguments["version"] = .string(newest?["id"]?.stringValue ?? "unknown")
        }
        return call
    }

    /// Makes every call and expects that the journal refuses it and that the vault stays as it is.
    private static func expectRefusals(
        _ given: ACPSessionToolsTests.Given, _ env: Env, _ calls: [Call]
    ) async throws {
        let before = try contents(env.root)
        let reasons = [
            "This path is not available to agents.", "protected with a password", JournalAgentAccess.unreadableMessage,
            "ot found",
        ]
        for call in calls {
            let reply = try await use(given, call)
            #expect(reply.contains("\"isError\":true"), "\(call.tool) \(call.arguments): \(reply)")
            #expect(reasons.contains { reply.contains($0) }, "\(call.tool) \(call.arguments): \(reply)")
            #expect(!reply.contains("needle"))
            #expect(try contents(env.root) == before, "after \(call.tool) \(call.arguments)")
        }
    }

    /// Makes the calls next to the journal, which leave it alone and do not tell what is in it.
    private static func expectNothingReached(_ given: ACPSessionToolsTests.Given, _ env: Env) async throws {
        let journal = try contents(env.root, below: "Trip")
        let trash = try contents(env.root, below: ".trash/Trip")
        #expect(!journal.isEmpty && !trash.isEmpty)
        for call in callsAround {
            let reply = try await use(given, call)
            #expect(!reply.contains("Trip") && !reply.contains("2026-12-"), "\(call.tool): \(reply)")
            #expect(try contents(env.root, below: "Trip") == journal, "after \(call.tool)")
            #expect(try contents(env.root, below: ".trash/Trip") == trash, "after \(call.tool)")
        }
    }

    private static func session(
        _ env: Env, _ record: URL, _ body: @escaping @Sendable (ACPSessionToolsTests.Given) async throws -> Void
    ) async throws {
        try await env.server.synchronize()
        try await env.live { port in
            try await connectAgent(port: port) { link in
                _ = try await link.next()
                try await link.send(#"{"event":"configure"}"#)
                try await link.open()
                try await body(try ACPSessionToolsTests.given(record))
            }
            try await env.sessionsEnded()
        }
    }

    @Test("a journal closed before the session takes nothing", arguments: [Closing.notOpen, .protected])
    func closedBefore(closing: Closing) async throws {
        let record = ACPSessionToolsTests.temporaryFile()
        let (env, store) = try await Self.server(record: record)
        try closing.close(env, store)
        try await Self.session(env, record) { given in
            try await Self.expectRefusals(given, env, Self.calls)
            try await Self.expectNothingReached(given, env)
        }
    }

    @Test("a journal closed while the session runs takes nothing until it is open again", arguments: Closing.allCases)
    func closedWhileRunning(closing: Closing) async throws {
        let record = ACPSessionToolsTests.temporaryFile()
        let (env, store) = try await Self.server(record: record)
        try await Self.session(env, record) { given in
            let first = try await Self.use(given, ("append_to_note", ["path": .string(Self.entry), "text": "first"]))
            #expect(first.contains("\"isError\":false"), "\(first)")
            // What the agent has learned while the journal was open does not help it later.
            var learned: [Call] = []
            for call in Self.calls { learned.append(try await Self.filled(call, given)) }

            try closing.close(env, store)
            try await Self.expectRefusals(given, env, learned)
            try await Self.expectNothingReached(given, env)

            try closing.open(env, store)
            for call in Self.calls {
                let reply = try await Self.use(given, try await Self.filled(call, given))
                #expect(reply.contains("\"isError\":false"), "\(call.tool) \(call.arguments): \(reply)")
            }
        }
    }
}
