import Foundation
import Testing

@testable import Note62dKit

private let base = """
    [vault]
    path = "/data/vault"

    [[tokens]]
    name = "agent"
    token = "agent-secret-0123456789abcdef"
    permission = "write"
    scopes = ["acp"]
    """

private func parse(_ extra: String) throws -> ServerConfiguration {
    try ServerConfiguration.parse(fileText: base + "\n" + extra, environment: [:])
}

private func failure(_ file: String) -> String? {
    do {
        _ = try ServerConfiguration.parse(fileText: file, environment: [:])
        return nil
    } catch let error as ConfigurationError {
        return error.message
    } catch {
        return "\(error)"
    }
}

struct ACPConfigurationTests {
    @Test func theAgentIsOffUnlessConfigured() throws {
        let configuration = try ServerConfiguration.parse(fileText: base, environment: [:])
        #expect(configuration.acp.agents.isEmpty)
        #expect(configuration.acp.agents(for: "default").isEmpty)
        #expect(configuration.tokens.first?.scopes == [.acp])
    }

    @Test func readsTheAgentsAndTheLimits() throws {
        let configuration = try parse(
            """
            [acp]
            connections = 3
            connections_per_token = 1
            configure_timeout_seconds = 7
            terminate_grace_seconds = 2
            max_snapshot_files = 1000
            max_file_bytes = 100000
            work_dir = "/var/tmp/agents"

            [[acp.agents]]
            name = "coder"
            command = "/usr/local/bin/agent"
            args = ["--acp", "--root", "{cwd}"]
            pass_env = ["API_KEY"]
            default = true

            [acp.agents.env]
            MODE = "headless"
            """)
        let acp = configuration.acp
        #expect(acp.connections == 3)
        #expect(acp.connectionsPerToken == 1)
        #expect(acp.configureTimeout == 7)
        #expect(acp.terminateGrace == 2)
        #expect(acp.maxSnapshotFiles == 1000)
        #expect(acp.maxFileBytes == 100_000)
        #expect(acp.workDirectory == "/var/tmp/agents")
        let agent = try #require(acp.agents.first)
        #expect(agent.name == "coder")
        #expect(agent.command == "/usr/local/bin/agent")
        #expect(agent.arguments == ["--acp", "--root", "{cwd}"])
        #expect(agent.environment == ["MODE": "headless"])
        #expect(agent.passEnvironment == ["API_KEY"])
        #expect(agent.isDefault)
        #expect(acp.agent(named: nil, vault: "default")?.name == "coder")
        #expect(acp.agent(named: "other", vault: "default") == nil)
    }

    @Test func refusesWhatWouldBeUnsafeOrUnclear() {
        let agent = "[[acp.agents]]\nname = \"a\"\ncommand = \"agent\"\n"
        let cases: [(String, String)] = [
            (agent + agent, "Two agents are named 'a'"),
            (agent + "vaults = [\"nowhere\"]\n", "unknown vault"),
            (agent + "[acp.agents.env]\nNOTE62D_TOKENS = \"x\"\n", "NOTE62D_"),
            (agent + "pass_env = [\"NOTE62D_TOKENS\"]\n", "NOTE62D_"),
            (agent + "pass_env = [\"bad name\"]\n", "not a name of an environment variable"),
            ("[[acp.agents]]\nname = \"a b\"\ncommand = \"agent\"\n", "name has 1 to 64"),
            ("[[acp.agents]]\nname = \"a\"\ncommand = \"-x\"\n", "not an option"),
            ("[[acp.agents]]\nname = \"a\"\n", "name and command"),
            ("[acp]\nwork_dir = \"relative\"\n", "absolute"),
            ("[acp]\nconnections = 0\n", "connections must be"),
            ("[acp]\nunknown = 1\n", "unknown"),
        ]
        for (extra, expected) in cases {
            let message = failure(base + "\n" + extra)
            #expect(message?.contains(expected) == true, "expected '\(expected)', got \(message ?? "no error")")
        }
    }

    @Test func aProposingTokenCannotHaveTheAgentScope() {
        let file = """
            [vault]
            path = "/data/vault"

            [[tokens]]
            name = "agent"
            token = "agent-secret-0123456789abcdef"
            permission = "propose"
            scopes = ["acp"]
            """
        let message = failure(file)
        #expect(message?.contains("acp scope") == true)
    }

    @Test func twoDefaultsForOneVaultAreRefused() {
        let defaults = """
            [[acp.agents]]
            name = "a"
            command = "agent"
            default = true

            [[acp.agents]]
            name = "b"
            command = "agent"
            default = true
            """
        let message = failure(base + "\n" + defaults)
        #expect(message?.contains("more than one default") == true)
    }
}
