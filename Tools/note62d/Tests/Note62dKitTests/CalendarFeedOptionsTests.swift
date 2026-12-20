import Foundation
import Hummingbird
import HummingbirdTesting
import Testing

@testable import Note62dKit

/// `all_day`, the token command and the refusal of a vault that is encrypted as a whole (issue #992). Synthetic
/// vaults only.
struct CalendarFeedOptionsTests {
    private func unfolded(_ response: TestResponse) -> String {
        body(response).replacingOccurrences(of: "\r\n ", with: "")
    }

    private func environment(allDay: Bool) async throws -> Env {
        try await Env { configuration in
            var feed = CalendarFeed(name: "Work", secret: feedSecret)
            feed.allDay = allDay
            feed.alarmMinutesBefore = 10
            configuration.feeds = [feed]
        }
    }

    @Test func aTaskWithATimeIsAnAllDayEventWhenAllDayIsOn() async throws {
        let env = try await environment(allDay: true)
        try Env.write(env.root, "Čas.md", "# Čas\n\n- [ ] Schůzka @2026-12-21 14:30\n")
        try await env.server.synchronize()
        try await env.run { client in
            try await client.execute(uri: "/ical/\(feedSecret)/tasks.ics", method: .get) { response in
                let calendar = unfolded(response)
                #expect(calendar.contains("SUMMARY:Schůzka"))
                #expect(calendar.contains("DTSTART;VALUE=DATE:20261221"))
                #expect(calendar.contains("DTEND;VALUE=DATE:20261222"))
                #expect(!calendar.contains("TZID"))
                #expect(!calendar.contains("VTIMEZONE"))
                #expect(!calendar.contains("VALARM"))
            }
        }
    }

    @Test func aTaskWithATimeKeepsItsTimeByDefault() async throws {
        let env = try await environment(allDay: false)
        try Env.write(env.root, "Čas.md", "# Čas\n\n- [ ] Schůzka @2026-12-21 14:30\n")
        try await env.server.synchronize()
        try await env.run { client in
            try await client.execute(uri: "/ical/\(feedSecret)/tasks.ics", method: .get) { response in
                let calendar = unfolded(response)
                #expect(calendar.contains("DTSTART;TZID=Europe/Prague:20261221T143000"))
                #expect(calendar.contains("VALARM"))
            }
        }
    }

    @Test func allDayIsReadFromTheConfiguration() throws {
        let file = """
            [vault]
            path = "/v"
            [[ical.feeds]]
            name = "f"
            token = "feed-all-secret-0123456789abc"
            all_day = true
            [[ical.feeds]]
            name = "g"
            token = "feed-two-secret-0123456789abc"
            """
        let configuration = try ServerConfiguration.parse(fileText: file, environment: [:])
        #expect(configuration.feeds.map(\.allDay) == [true, false])
    }

    @Test func tagListsAreReadFromTheConfiguration() throws {
        let file = """
            [vault]
            path = "/v"
            [[ical.feeds]]
            name = "All"
            token = "feed-all-secret-0123456789abc"
            exclude_tags = ["birthday", "#Svátek"]
            [[ical.feeds]]
            name = "Birthdays"
            token = "feed-two-secret-0123456789abc"
            tags = ["birthday", "birthday"]
            [[ical.feeds]]
            name = "Old"
            token = "feed-old-secret-0123456789abc"
            tag = "kolo"
            """
        let feeds = try ServerConfiguration.parse(fileText: file, environment: [:]).feeds
        #expect(feeds[0].excludeTags == ["birthday", "#Svátek"] && feeds[0].tags.isEmpty)
        #expect(feeds[1].tags == ["birthday", "birthday"] && feeds[1].excludeTags.isEmpty)
        #expect(feeds[2].tag == "kolo" && feeds[2].tags.isEmpty)
    }

    @Test func badTagListsAreConfigurationErrors() {
        func message(_ lines: String) -> String? {
            let file =
                "[vault]\npath = \"/v\"\n[[ical.feeds]]\nname = \"f\"\ntoken = \"feed-all-secret-0123456789abc\"\n"
                + lines
            do {
                _ = try ServerConfiguration.parse(fileText: file, environment: [:])
                return nil
            } catch let error as ConfigurationError {
                return error.message
            } catch {
                return "\(error)"
            }
        }
        #expect(message("tag = \"a\"\ntags = [\"b\"]\n")?.contains("either tag or tags") == true)
        #expect(message("tags = []\n")?.contains("must not be empty") == true)
        #expect(message("exclude_tags = []\n")?.contains("must not be empty") == true)
        #expect(message("tags = [\"\"]\n")?.contains("is not a tag") == true)
        #expect(message("tags = [\"#\"]\n")?.contains("is not a tag") == true)
        #expect(message("exclude_tags = [\"two words\"]\n")?.contains("is not a tag") == true)
        #expect(message("tags = \"a\"\n")?.contains("must be a list of strings") == true)
        #expect(message("tags = [\"a\"]\n") == nil)
    }

    @Test func theFeedFiltersTheTasksByTags() async throws {
        let env = try await Env { configuration in
            var feed = CalendarFeed(name: "Work", secret: feedSecret)
            feed.excludeTags = ["narozeniny"]
            configuration.feeds = [feed]
        }
        try Env.write(
            env.root, "Tagy.md", "# T\n\n- [ ] Dort @2026-12-22 #narozeniny\n- [ ] Nákup @2026-12-22 #kolo\n")
        try await env.server.synchronize()
        try await env.run { client in
            try await client.execute(uri: "/ical/\(feedSecret)/tasks.ics", method: .get) { response in
                #expect(unfolded(response).contains("SUMMARY:Nákup"))
                #expect(!unfolded(response).contains("Dort"))
            }
        }
    }

    @Test func newTokensAreLongRandomAndUrlSafe() {
        let tokens = (0..<20).map { _ in FeedCommands.newToken() }
        #expect(Set(tokens).count == tokens.count)
        for token in tokens {
            #expect(token.count >= 32)  // 128 bits as hexadecimal digits
            #expect(token.allSatisfy { $0.isHexDigit && !$0.isUppercase })
        }
    }

    @Test func aNewTokenCanBeUsedAsTheTokenOfAFeed() throws {
        let token = FeedCommands.newToken()
        let file = """
            [vault]
            path = "/v"
            [[ical.feeds]]
            name = "f"
            token = "\(token)"
            """
        #expect(try ServerConfiguration.parse(fileText: file, environment: [:]).feeds.first?.secret == token)
    }

    @Test func aReplacedTokenOpensNothingAnymore() async throws {
        let replacement = FeedCommands.newToken()
        let env = try await Env { configuration in
            configuration.feeds = [CalendarFeed(name: "Work", secret: replacement)]
        }
        try await env.run { client in
            try await client.execute(uri: "/ical/\(feedSecret)/tasks.ics", method: .get) { response in
                #expect(response.status == .notFound)
            }
            try await client.execute(uri: "/ical/\(replacement)/tasks.ics", method: .get) { response in
                #expect(response.status == .ok)
            }
        }
    }

    @Test func aFeedOnAVaultEncryptedAsAWholeRefusesTheStart() async throws {
        do {
            _ = try await Env(prepare: { configuration in
                try Env.write(
                    URL(fileURLWithPath: configuration.vaults[0].path, isDirectory: true), "n62-vault.json",
                    "{\"format\": \"note62-vault\"}")
            })
            Issue.record("the server started")
        } catch let error as ConfigurationError {
            #expect(error.message.contains("Feed 'Work'"))
            #expect(error.message.contains("encrypted as a whole"))
        }
    }

    @Test func aVaultEncryptedAsAWholeWithoutFeedsStarts() async throws {
        _ = try await Env(
            adjust: { $0.feeds = [] },
            prepare: { configuration in
                try Env.write(
                    URL(fileURLWithPath: configuration.vaults[0].path, isDirectory: true), "n62-vault.json",
                    "{\"format\": \"note62-vault\"}")
            })
    }
}
