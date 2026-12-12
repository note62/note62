import Foundation
import Testing

@testable import Note62dKit

private let fullFile = """
    # note62d.toml
    [vault]
    path = "/data/vault"
    index_dir = "/data/index"
    exclude = ["Private", "Work/Secret"]
    allow_init = true

    [server]
    host = "0.0.0.0"
    port = 9000
    timezone = "Europe/Prague"
    allowed_origins = ["https://notes.example.org"]

    [[tokens]]
    name = "claude"
    token = "claude-secret-0123456789abcdef"
    permission = "read"

    [[tokens]]
    name = "codex"
    token = "codex-secret-0123456789abcdef"
    permission = "write"

    [[ical.feeds]]
    name = "All"
    token = "feed-all-secret-0123456789abc"

    [[ical.feeds]]
    name = "Work"
    token = "feed-work-secret-0123456789ab"
    folder = "Work"
    tag = "kolo"
    event_minutes = 30
    alarm_minutes = 10
    completed_days = 7
    """

private func parse(_ file: String?, _ environment: [String: String] = [:]) throws -> ServerConfiguration {
    try ServerConfiguration.parse(fileText: file, environment: environment)
}

private func message(_ file: String?, _ environment: [String: String] = [:]) -> String? {
    do {
        _ = try parse(file, environment)
        return nil
    } catch let error as ConfigurationError {
        return error.message
    } catch {
        return "\(error)"
    }
}

struct ConfigurationTests {
    @Test func readsTheWholeFile() throws {
        let configuration = try parse(fullFile)
        #expect(configuration.vaultPath == "/data/vault")
        #expect(configuration.indexDirectory == "/data/index")
        #expect(configuration.excludedFolders == ["Private", "Work/Secret"])
        #expect(configuration.allowInit)
        #expect(configuration.host == "0.0.0.0")
        #expect(configuration.port == 9000)
        #expect(configuration.timeZone.identifier == "Europe/Prague")
        #expect(configuration.allowedOrigins == ["https://notes.example.org"])
        #expect(
            configuration.tokens == [
                AccessToken(name: "claude", secret: "claude-secret-0123456789abcdef", permission: .read),
                AccessToken(name: "codex", secret: "codex-secret-0123456789abcdef", permission: .write),
            ])
        #expect(configuration.feeds.count == 2)
        #expect(configuration.feeds[0].folder == nil)
        #expect(configuration.feeds[0].eventMinutes == 15)
        #expect(configuration.feeds[1].folder == "Work")
        #expect(configuration.feeds[1].tag == "kolo")
        #expect(configuration.feeds[1].eventMinutes == 30)
        #expect(configuration.feeds[1].alarmMinutesBefore == 10)
        #expect(configuration.feeds[1].completedDays == 7)
    }

    @Test func defaultsAreSafe() throws {
        let configuration = try parse(nil, ["NOTE62D_VAULT": "/vault"])
        #expect(configuration.host == "127.0.0.1")
        #expect(configuration.port == 8062)
        #expect(configuration.timeZone == TimeZone(identifier: "UTC"))
        #expect(configuration.tokens.isEmpty)
        #expect(configuration.feeds.isEmpty)
        #expect(!configuration.allowInit)
    }

    @Test func theEnvironmentWins() throws {
        let configuration = try parse(
            fullFile,
            [
                "NOTE62D_VAULT": "/other", "NOTE62D_PORT": "8100", "NOTE62D_HOST": "::1", "NOTE62D_INDEX_DIR": "/idx",
                "NOTE62D_TIMEZONE": "UTC", "NOTE62D_EXCLUDE": "A, B/C,", "NOTE62D_ALLOW_INIT": "false",
                "NOTE62D_ALLOWED_ORIGINS": "https://a.example, https://b.example",
            ])
        #expect(configuration.vaultPath == "/other")
        #expect(configuration.port == 8100)
        #expect(configuration.host == "::1")
        #expect(configuration.indexDirectory == "/idx")
        #expect(configuration.timeZone == TimeZone(identifier: "UTC"))
        #expect(configuration.excludedFolders == ["A", "B/C"])
        #expect(!configuration.allowInit)
        #expect(configuration.allowedOrigins == ["https://a.example", "https://b.example"])
    }

    @Test func tokensAndFeedsFromTheEnvironmentAreAdded() throws {
        let configuration = try parse(
            nil,
            [
                "NOTE62D_VAULT": "/vault",
                "NOTE62D_TOKENS": "agent:read:agent-secret-0123456789abcd, admin:write:admin-secret:with:colons-0123",
                "NOTE62D_ICAL_FEEDS": "mine:calendar-secret-0123456789abc",
            ])
        #expect(configuration.tokens.map(\.name) == ["agent", "admin"])
        #expect(configuration.tokens.map(\.permission) == [.read, .write])
        #expect(configuration.tokens[1].secret == "admin-secret:with:colons-0123")
        #expect(configuration.feeds.map(\.name) == ["mine"])
        #expect(configuration.feeds[0].secret == "calendar-secret-0123456789abc")
    }

    @Test func requiresAVault() {
        #expect(message(nil)?.contains("vault is not set") == true)
        #expect(message("[server]\nport = 1\n")?.contains("vault is not set") == true)
    }

    @Test func rejectsBadValues() {
        let vault = "[vault]\npath = \"/v\"\n"
        #expect(message(vault + "[server]\nport = 0\n")?.contains("port") == true)
        #expect(message(vault + "[server]\nport = 70000\n")?.contains("port") == true)
        #expect(message(vault + "[server]\nport = \"80\"\n")?.contains("must be a number") == true)
        #expect(message(vault + "[server]\ntimezone = \"Mars/Base\"\n")?.contains("Unknown time zone") == true)
        #expect(message(vault, ["NOTE62D_PORT": "abc"])?.contains("NOTE62D_PORT") == true)
        #expect(message(vault, ["NOTE62D_ALLOW_INIT": "maybe"])?.contains("true or false") == true)
        #expect(message(vault, ["NOTE62D_TOKENS": "broken"])?.contains("name:read|write|propose:secret") == true)
        #expect(message(vault, ["NOTE62D_ICAL_FEEDS": "broken"])?.contains("name:secret") == true)
    }

    @Test func rejectsUnknownSettings() {
        #expect(message("[vault]\npath = \"/v\"\npaht = 1\n")?.contains("Unknown setting 'paht'") == true)
        #expect(message("[vault]\npath = \"/v\"\n[servr]\n")?.contains("Unknown setting 'servr'") == true)
        let token = "[[tokens]]\nname = \"a\"\ntoken = \"aaaaaaaaaaaaaaaaaaaaaaaa\"\nright = \"read\"\n"
        #expect(message("[vault]\npath = \"/v\"\n" + token)?.contains("Unknown setting 'right'") == true)
    }

    @Test func rejectsBadTokens() {
        func tokens(_ body: String) -> String? { message("[vault]\npath = \"/v\"\n" + body) }
        let good = "token = \"abcdefghijklmnopqrstuvwxyz\"\n"
        #expect(tokens("[[tokens]]\nname = \"a\"\ntoken = \"short\"\n")?.contains("too short") == true)
        #expect(tokens("[[tokens]]\nname = \"a\"\n")?.contains("needs name and token") == true)
        #expect(
            tokens("[[tokens]]\nname = \"a\"\n" + good + "permission = \"admin\"\n")?.contains("read, write or propose")
                == true)
        #expect(
            tokens("[[tokens]]\nname = \"a\"\ntoken = \"change-me-generate-a-token-here\"\n")?
                .contains("placeholder") == true)
        #expect(
            tokens("[[tokens]]\nname = \"a\"\ntoken = \"abcdef ghijklmnopqrstuvwxyz\"\n")?.contains("spaces") == true)
        #expect(
            tokens(
                "[[tokens]]\nname = \"a\"\n" + good
                    + "[[tokens]]\nname = \"a\"\ntoken = \"zyxwvutsrqponmlkjihgfedcba\"\n")?
                .contains("named 'a'") == true)
    }

    @Test func aSecretIsNotSharedBetweenTokensAndFeeds() {
        let secret = "shared-secret-0123456789abcdef"
        let file = """
            [vault]
            path = "/v"
            [[tokens]]
            name = "a"
            token = "\(secret)"
            [[ical.feeds]]
            name = "f"
            token = "\(secret)"
            """
        #expect(message(file)?.contains("same secret") == true)
    }

    @Test func reportsTOMLErrorsWithTheLine() {
        #expect(message("[vault]\npath = /v\n")?.hasPrefix("Invalid note62d.toml, line 2") == true)
        #expect(message("[vault\n")?.contains("line 1") == true)
    }

    @Test func theExampleFileIsValidOnceThePlaceholdersAreReplaced() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("note62d.example.toml")
        let example = try String(contentsOf: url, encoding: .utf8)
        #expect(message(example)?.contains("placeholder") == true)
        let configuration = try parse(example.replacingOccurrences(of: "change-me-", with: "my-own-secret-"))
        #expect(configuration.tokens.count == 1)
        #expect(configuration.feeds.map(\.name) == ["All", "Work"])
        #expect(configuration.feeds[1].folder == "Work")
        #expect(configuration.feeds[1].eventMinutes == 30)
        #expect(configuration.excludedFolders == ["Private"])
    }

    @Test func anExclusionThatCouldNeverMatchIsAnError() {
        for bad in ["./Private", "Work/../Private", "/Private", "."] {
            let file = "[vault]\npath = \"/v\"\nexclude = [\"\(bad)\"]\n"
            #expect(message(file)?.contains("Invalid excluded folder") == true, "\(bad)")
            #expect(
                message(nil, ["NOTE62D_VAULT": "/v", "NOTE62D_EXCLUDE": bad])?.contains("Invalid excluded") == true)
        }
        #expect(
            (try? parse("[vault]\npath = \"/v\"\nexclude = [\"Work//Secret/\"]\n"))?.excludedFolders == ["Work/Secret"])
    }
}
