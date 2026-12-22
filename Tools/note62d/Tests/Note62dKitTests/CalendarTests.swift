import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing
import VaultKit

@testable import Note62dKit

struct CalendarTests {
    private func unfolded(_ response: TestResponse) -> String {
        body(response).replacingOccurrences(of: "\r\n ", with: "")
    }

    @Test func servesTheTasksOfTheFeedAsAnEventCalendar() async throws {
        let env = try await Env()
        try await env.run { client in
            try await client.execute(uri: "/ical/\(feedSecret)/tasks.ics", method: .get) { response in
                #expect(response.status == .ok)
                #expect(response.headers[.contentType] == "text/calendar; charset=utf-8")
                let calendar = unfolded(response)
                #expect(calendar.hasPrefix("BEGIN:VCALENDAR\r\n"))
                #expect(calendar.contains("X-WR-CALNAME:Work"))
                #expect(calendar.contains("X-WR-TIMEZONE:Europe/Prague"))
                #expect(calendar.contains("BEGIN:VEVENT"))
                #expect(calendar.contains("SUMMARY:Odevzdat zprávu"))
                #expect(calendar.contains("DTSTART;VALUE=DATE:20261218"))
                #expect(calendar.contains("@note62d"))
                // The task of an excluded folder is not exported, a task that was done long ago either.
                #expect(!calendar.contains("Tajný úkol"))
                #expect(!calendar.contains("Hotovo"))
                #expect(response.headers[.eTag] != nil)
                #expect(response.headers[.lastModified]?.hasSuffix("GMT") == true)
            }
        }
    }

    /// The item of the feed whose `SUMMARY` is `summary`, as its unfolded lines.
    private func item(_ summary: String, in calendar: String) -> [String] {
        let lines = calendar.components(separatedBy: "\r\n")
        var current: [String] = []
        for line in lines {
            if line.hasPrefix("BEGIN:VEVENT") || line.hasPrefix("BEGIN:VTODO") { current = [] }
            current.append(line)
            let ends = line.hasPrefix("END:VEVENT") || line.hasPrefix("END:VTODO")
            if ends, current.contains("SUMMARY:\(summary)") {
                return current
            }
        }
        return []
    }

    private func value(_ name: String, of item: [String]) -> String? {
        item.first { $0.hasPrefix(name + ":") }.map { String($0.dropFirst(name.count + 1)) }
    }

    /// The link names the vault by its ID (#1026) and the note by its stable ID (#1030), in both variants.
    @Test func linksCarryTheVaultIDAndTheNoteIDInBothVariants() async throws {
        let env = try await Env()
        try Env.write(env.root, "Projekt.md", "---\nid: projekt 1\n---\n# Projekt\n\n- [ ] Zavolat @2026-12-18\n")
        try await env.server.synchronize()
        let id = try Vault.open(at: env.root).id.uuidString.lowercased()
        try await env.run { client in
            for (feed, component) in [("tasks.ics", "VEVENT"), ("tasks-vtodo.ics", "VTODO")] {
                try await client.execute(uri: "/ical/\(feedSecret)/\(feed)", method: .get) { response in
                    let calendar = unfolded(response)
                    #expect(calendar.contains("BEGIN:\(component)"))
                    let task = item("Zavolat", in: calendar)
                    let url = try #require(value("URL", of: task))
                    #expect(url == "note62://open?vault=\(id)&note=projekt%201", "\(feed)")
                    // DESCRIPTION gives the path and repeats the link after the escaped line break.
                    #expect(value("DESCRIPTION", of: task) == "Projekt.md\\n" + url, "\(feed)")
                    #expect(value("UID", of: task)?.hasPrefix("projekt%201/") == true, "\(feed)")
                }
            }
        }
    }

    /// A task of a note without an ID is in the feed as usual: no link, the identity the index gave it, and the
    /// note stays as it was (the owner's decision on #1030).
    @Test func aNoteWithoutAnIDIsExportedWithoutALink() async throws {
        let env = try await Env()
        let before = try String(contentsOf: env.root.appendingPathComponent("Plán.md"), encoding: .utf8)
        let indexed = try #require(try await env.server.index.allTasks().first { $0.task.text == "Odevzdat zprávu" })
        #expect(indexed.noteStableID == nil)
        try await env.run { client in
            try await client.execute(uri: "/ical/\(feedSecret)/tasks.ics", method: .get) { response in
                let task = item("Odevzdat zprávu !!", in: unfolded(response))
                #expect(!task.isEmpty)
                #expect(value("URL", of: task) == nil)
                #expect(value("DESCRIPTION", of: task) == "Plán.md")
                #expect(value("UID", of: task) == indexed.id + "@note62d")
            }
        }
        #expect(try String(contentsOf: env.root.appendingPathComponent("Plán.md"), encoding: .utf8) == before)
    }

    /// End to end (#1030): after the feed was read, the note is renamed and moved to another folder. The event keeps
    /// its `UID` and its link, and the link still names the note.
    @Test func aRenamedAndMovedNoteKeepsItsEventsAndItsLink() async throws {
        let env = try await Env()
        let text =
            "---\nid: 7f3c2a10-1111-4222-8333-944455556666\n---\n# Kolo\n\n"
            + "- [ ] Promazat řetěz @2026-12-18\n- [ ] Nafouknout kola @2026-12-19 ^kola\n"
        try Env.write(env.root, "Inbox/Kolo.md", text)
        try await env.server.synchronize()
        let uri = "/ical/\(feedSecret)/tasks.ics"
        let vault = try Vault.open(at: env.root).id.uuidString.lowercased()
        let link = "note62://open?vault=\(vault)&note=7f3c2a10-1111-4222-8333-944455556666"
        let root = env.root
        let server = env.server
        try await env.run { client in
            let first = try await client.execute(uri: uri, method: .get) { unfolded($0) }
            var uids: [String: String] = [:]
            for summary in ["Promazat řetěz", "Nafouknout kola"] {
                let task = item(summary, in: first)
                uids[summary] = try #require(value("UID", of: task))
                #expect(value("URL", of: task) == link)
            }
            #expect(uids["Nafouknout kola"] == "7f3c2a10-1111-4222-8333-944455556666/^kola@note62d")

            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("Sport/Archiv"), withIntermediateDirectories: true)
            try FileManager.default.moveItem(
                at: root.appendingPathComponent("Inbox/Kolo.md"),
                to: root.appendingPathComponent("Sport/Archiv/Kolo 2027.md"))
            try await server.synchronize()

            let second = try await client.execute(uri: uri, method: .get) { unfolded($0) }
            for summary in ["Promazat řetěz", "Nafouknout kola"] {
                let task = item(summary, in: second)
                #expect(value("UID", of: task) == uids[summary], "\(summary)")
                #expect(value("URL", of: task) == link)
                #expect(value("DESCRIPTION", of: task) == "Sport/Archiv/Kolo 2027.md\\n" + link)
            }
        }
        let opened = try await env.server.index.note(stableID: "7f3c2a10-1111-4222-8333-944455556666")
        #expect(opened?.path == "Sport/Archiv/Kolo 2027.md")
    }

    /// Copies of a note share its ID: both keep their events, the copy whose path sorts later with the identity
    /// the index gave its tasks.
    @Test func copiesOfANoteKeepAllTheirEvents() async throws {
        let env = try await Env()
        let text = "---\nid: same\n---\n- [ ] Zavolat @2026-12-18 ^z\n"
        try Env.write(env.root, "A.md", text)
        try Env.write(env.root, "B.md", text)
        try await env.server.synchronize()
        let indexed = try await env.server.index.allTasks().filter { $0.noteStableID == "same" }
        let exported = CalendarEndpoint.calendarTasks(indexed)
        #expect(exported.map(\.entry.notePath) == ["A.md", "B.md"])
        #expect(exported.map(\.id) == ["same/^z", indexed[1].id])
        #expect(exported.map(\.noteID) == ["same", "same"])
        try await env.run { client in
            let calendar = try await client.execute(uri: "/ical/\(feedSecret)/tasks.ics", method: .get) { unfolded($0) }
            #expect(calendar.components(separatedBy: "SUMMARY:Zavolat").count == 3)
        }
    }

    @Test func theTodoVariantHasTodos() async throws {
        let env = try await Env()
        try await env.run { client in
            try await client.execute(uri: "/ical/\(feedSecret)/tasks-vtodo.ics", method: .get) { response in
                #expect(response.status == .ok)
                #expect(body(response).contains("BEGIN:VTODO"))
                #expect(!body(response).contains("BEGIN:VEVENT"))
            }
        }
    }

    @Test func unknownTokensAreAnonymous404s() async throws {
        let env = try await Env()
        try await env.run { client in
            // The MCP tokens do not open the calendar, and the calendar token does not open MCP.
            for secret in ["nope", readSecret, writeSecret, String(feedSecret.dropLast())] {
                try await client.execute(uri: "/ical/\(secret)/tasks.ics", method: .get) { response in
                    #expect(response.status == .notFound, "secret '\(secret)'")
                }
            }
            try await client.execute(uri: "/ical/tasks.ics", method: .get) { response in
                #expect(response.status == .notFound)
            }
            try await client.execute(
                uri: "/mcp", method: .post,
                headers: [.authorization: "Bearer \(feedSecret)"], body: rpc("tools/list")
            ) { response in
                #expect(response.status == .unauthorized)
            }
        }
    }

    @Test func conditionalRequestsGet304() async throws {
        let env = try await Env()
        try await env.run { client in
            let uri = "/ical/\(feedSecret)/tasks.ics"
            let first = try await client.execute(uri: uri, method: .get) { $0 }
            let etag = try #require(first.headers[.eTag])
            let again = try await client.execute(uri: uri, method: .get) { $0 }
            #expect(again.headers[.eTag] == etag)
            #expect(body(again) == body(first))

            for condition in [etag, "W/\(etag)", "\"other\", \(etag)", "*"] {
                try await client.execute(uri: uri, method: .get, headers: [.ifNoneMatch: condition]) { response in
                    #expect(response.status == .notModified, "If-None-Match: \(condition)")
                    #expect(response.body.readableBytes == 0)
                }
            }
            try await client.execute(uri: uri, method: .get, headers: [.ifNoneMatch: "\"other\""]) { response in
                #expect(response.status == .ok)
            }
        }
    }

    @Test func aChangeOfTheIndexChangesTheFeed() async throws {
        let env = try await Env()
        try await env.run { client in
            let uri = "/ical/\(feedSecret)/tasks.ics"
            let before = try await client.execute(uri: uri, method: .get) { $0 }
            try Env.write(env.root, "Nový.md", "# Nový\n\n- [ ] Zalít kytky @2026-12-20 10:30\n")
            try await env.server.synchronize()
            let after = try await client.execute(uri: uri, method: .get) { $0 }
            #expect(unfolded(after).contains("SUMMARY:Zalít kytky"))
            #expect(after.headers[.eTag] != before.headers[.eTag])
        }
    }

    @Test func aNoteLockedAfterIndexingIsNotExportedEvenFromTheCache() async throws {
        let env = try await Env()
        try await env.run { client in
            let uri = "/ical/\(feedSecret)/tasks.ics"
            try Env.write(env.root, "Zamknout.md", "# Z\n\n- [ ] Citlivý úkol @2026-12-20\n")
            try await env.server.synchronize()
            let before = try await client.execute(uri: uri, method: .get) { $0 }
            #expect(unfolded(before).contains("Citlivý úkol"))
            // The note is locked, but the index (and the watcher) have not heard of it yet.
            try Env.write(env.root, "Zamknout.md.n62lock", "N62LOCK payload")
            let after = try await client.execute(uri: uri, method: .get) { $0 }
            #expect(!unfolded(after).contains("Citlivý úkol"))
            #expect(after.headers[.eTag] != before.headers[.eTag])
        }
    }

    @Test func aFeedFiltersByFolder() async throws {
        let env = try await Env { configuration in
            var feed = CalendarFeed(name: "Elsewhere", secret: feedSecret)
            feed.folder = "Neexistuje"
            configuration.feeds = [feed]
        }
        try await env.run { client in
            try await client.execute(uri: "/ical/\(feedSecret)/tasks.ics", method: .get) { response in
                #expect(response.status == .ok)
                #expect(!body(response).contains("BEGIN:VEVENT"))
            }
        }
    }

    @Test func theCalendarWaitsForTheIndex() async throws {
        let env = try await Env(ready: false)
        try await env.run { client in
            try await client.execute(uri: "/ical/\(feedSecret)/tasks.ics", method: .get) { response in
                #expect(response.status == .serviceUnavailable)
            }
            // The answer for an unknown token does not depend on the state.
            try await client.execute(uri: "/ical/nope/tasks.ics", method: .get) { response in
                #expect(response.status == .notFound)
            }
        }
    }

    @Test func etagHelpers() {
        #expect(CalendarEndpoint.fingerprint(Data("a".utf8)) != CalendarEndpoint.fingerprint(Data("b".utf8)))
        #expect(CalendarEndpoint.fingerprint(Data("a".utf8)) == CalendarEndpoint.fingerprint(Data("a".utf8)))
        #expect(CalendarEndpoint.matches(ifNoneMatch: "\"x\" , W/\"y\"", etag: "\"y\""))
        #expect(!CalendarEndpoint.matches(ifNoneMatch: "\"x\"", etag: "\"y\""))
        #expect(CalendarEndpoint.httpDate(Date(timeIntervalSince1970: 0)) == "Thu, 01 Jan 1970 00:00:00 GMT")
    }
}

struct IndexingTests {
    @Test func theIndexFollowsChangesOnDisk() async throws {
        let env = try await Env(ready: false)
        let indexing = Task { await env.server.indexAndWatch() }
        defer { indexing.cancel() }
        func wait(_ condition: () async throws -> Bool) async throws -> Bool {
            for _ in 0..<150 {
                if try await condition() { return true }
                try await Task.sleep(for: .milliseconds(100))
            }
            return false
        }
        #expect(try await wait { await env.server.state.phase == .ready })
        #expect(try await env.server.index.note(atPath: "Ostatní.md") != nil)

        try Env.write(env.root, "Přidaná.md", "# Přidaná\n")
        #expect(try await wait { try await env.server.index.note(atPath: "Přidaná.md") != nil })
        try FileManager.default.removeItem(at: env.root.appendingPathComponent("Přidaná.md"))
        #expect(try await wait { try await env.server.index.note(atPath: "Přidaná.md") == nil })
        indexing.cancel()
        await indexing.value
    }
}
