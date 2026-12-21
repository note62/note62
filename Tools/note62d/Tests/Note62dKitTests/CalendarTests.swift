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

    @Test func linksCarryTheVaultIDAndTheNameInBothVariants() async throws {
        let env = try await Env()
        let id = try Vault.open(at: env.root).id.uuidString.lowercased()
        try await env.run { client in
            for (feed, component) in [("tasks.ics", "VEVENT"), ("tasks-vtodo.ics", "VTODO")] {
                try await client.execute(uri: "/ical/\(feedSecret)/\(feed)", method: .get) { response in
                    let calendar = unfolded(response)
                    let lines = calendar.components(separatedBy: "\r\n")
                    let prefix = "note62://open?id=\(id)&path="
                    #expect(calendar.contains("BEGIN:\(component)"))
                    // The spelling of the path is the one of the file system; the ID and the name are what counts.
                    let url = try #require(lines.first { $0.hasPrefix("URL:") })
                    #expect(url.hasPrefix("URL:" + prefix), "\(feed)")
                    #expect(url.hasSuffix("&vault=vault"), "\(feed)")
                    // DESCRIPTION repeats it after the escaped line break.
                    let description = try #require(lines.first { $0.hasPrefix("DESCRIPTION:") })
                    #expect(description.contains("\\n" + String(url.dropFirst(4))), "\(feed)")
                }
            }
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
