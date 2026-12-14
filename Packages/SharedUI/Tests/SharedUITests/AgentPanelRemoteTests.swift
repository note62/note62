import AgentKit
import Foundation
import Testing

@testable import SharedUI

/// The panel over a remote ACP agent: the server is a scripted socket in the process, the agent is a script, and no
/// pause is real time. Nothing reaches the network and no model is asked anything.
@MainActor
@Suite struct AgentPanelRemoteTests {
    // MARK: Choosing the agent

    @Test func aRemoteAgentIsOfferedNextToTheOthersAndIsChosenLikeThem() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        #expect(setup.panel.remoteChoices == [.remote(setup.agentID)])
        #expect(setup.panel.choices.contains(.remote(setup.agentID)))
        #expect(setup.panel.remoteAgentTitle(setup.agentID) == "Server Agent")
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(setup.panel.backend == .remote(setup.agentID))
        #expect(setup.panel.currentAgentName == "Server Agent")
        #expect(setup.panel.remoteAgentName == "Server Agent")
        #expect(setup.panel.availability == .ready)
        #expect(!setup.panel.isSelected(.anthropic))
        // An agent the settings do not know cannot be chosen.
        setup.panel.selectBackend(.remote("remote-unknown"))
        #expect(setup.panel.backend == .remote(setup.agentID))
    }

    @Test func aRemoteAgentWorksInTheSandboxedBuildWhereLocalOnesDoNot() async throws {
        let setup = try await RemoteSetup.make(sandboxed: true)
        defer { setup.finish() }
        #expect(setup.panel.acpChoices.isEmpty)
        #expect(setup.panel.choices.contains(.remote(setup.agentID)))
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(setup.panel.availability == .ready)
        setup.connector.serve(ScriptedACPAgent([[.text("Hello from the server.")]]))
        #expect(await setup.ask("Hi"))
        #expect(setup.answers == ["Hello from the server."])
    }

    @Test func anAgentThatIsSwitchedOffInTheSettingsIsNotOffered() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.settings.setAgent(AgentChoiceKey.remote(setup.agentID), enabled: false)
        #expect(setup.panel.remoteChoices.isEmpty)
        #expect(!setup.panel.choices.contains(.remote(setup.agentID)))
    }

    @Test func anAgentRemovedFromTheSettingsTakesTheConversationBackToTheApi() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.panel.selectBackend(.remote(setup.agentID))
        await setup.settings.removeRemoteAgent(setup.agentID)
        #expect(setup.panel.availability == .acpAgentMissing)
        setup.panel.applySettings()
        #expect(setup.panel.backend == .api)
    }

    // MARK: A conversation

    @Test func theConversationIsLedLikeOneWithALocalAgent() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.settings.setPermission(.drafts)
        _ = setup.settings.addExcludedFolder("Secret")
        let agent = ScriptedACPAgent([
            [
                .plan([.init("Read the note", "in_progress")]),
                .toolCall(id: "t1", title: "Read Garden.md", kind: "read", status: "completed"),
                .text("Two "), .text("tasks."),
            ],
            [.text("Done.")],
        ])
        let socket = setup.connector.serve(agent)
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("What is open?"))
        #expect(setup.answers == ["Two tasks."])
        #expect(setup.failures.isEmpty)
        // The second message goes over the same connection and the same session.
        #expect(await setup.ask("And now?"))
        #expect(setup.answers == ["Two tasks.", "Done."])
        #expect(setup.connector.requests.count == 1)
        #expect(await eventually { setup.panel.remoteConnection.status == .connected })
        // What the server got: the token in a header only, the rules in `configure`, a root `cwd`, no MCP servers.
        let request = try #require(setup.connector.requests.first)
        #expect(request.headers["Authorization"] == "Bearer \(panelRemoteToken)")
        #expect(request.headers["X-Note62-Agent"] == "claude")
        #expect(!request.url.absoluteString.contains(panelRemoteToken))
        let configure = try #require(socket.configuration)
        #expect(configure["permission"]?.stringValue == "drafts")
        #expect(configure["excludedFolders"]?.arrayValue?.compactMap(\.stringValue) == ["Secret"])
        #expect(agent.workingDirectory == "/")
        #expect(agent.mcpServers.isEmpty)
    }

    @Test func theAgentGetsNoFilesAndNoTerminalOfThisMac() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let agent = ScriptedACPAgent([[.read(path: "Garden.md"), .text("Done.")]])
        setup.connector.serve(agent)
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Read it"))
        // The client does not offer `fs/*`, so the request of the agent is refused, and nothing was read.
        #expect(agent.outcomes.contains { $0.hasPrefix("read:error:") })
        let initialize = agent.messages.first { $0["method"]?.stringValue == "initialize" }
        let capabilities = initialize?["params"]?["clientCapabilities"]
        #expect(capabilities?["fs"]?["readTextFile"]?.boolValue == false)
        #expect(capabilities?["fs"]?["writeTextFile"]?.boolValue == false)
    }

    @Test func theOpenNoteGoesAsANameInTheVaultNotAsAPathOfThisMac() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let agent = ScriptedACPAgent([[.text("Seen.")]])
        setup.connector.serve(agent)
        setup.panel.selectBackend(.remote(setup.agentID))
        setup.session.open("Garden.md")
        #expect(await eventually { setup.session.openNote?.path == "Garden.md" })
        setup.panel.refreshContext()
        #expect(await setup.ask("Look"))
        let texts = promptTexts(agent)
        #expect(texts.contains("Note in the vault: Garden.md"))
        #expect(!texts.contains { $0.contains(setup.folder.url.path) })
    }

    // MARK: The server refuses

    @Test func aRefusedTokenIsShownAndNotTriedAgainUntilTheNextMessage() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.connector.answer { $0.reject(status: 401) }
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Hi"))
        #expect(setup.failures == [.remoteLink(.authentication(.rejected(status: 401)))])
        #expect(
            await eventually {
                setup.panel.remoteConnection.status == .refused(.authentication(.rejected(status: 401)))
            })
        #expect(setup.connector.requests.count == 1)
        // The token is replaced; the next message connects (the person does not have to do anything else).
        setup.connector.serve(ScriptedACPAgent([[.text("Welcome.")]]))
        #expect(await setup.ask("Again"))
        #expect(setup.answers == ["Welcome."])
        #expect(setup.connector.requests.count == 2)
        #expect(await eventually { setup.panel.remoteConnection.status == .connected })
    }

    @Test func aMissingTokenIsAskedForInTheSettings() async throws {
        let setup = try await RemoteSetup.make(token: nil)
        defer { setup.finish() }
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Hi"))
        #expect(setup.failures == [.remoteLink(.authentication(.missingToken))])
        #expect(setup.connector.requests.isEmpty)
        #expect(RemoteAgentIssue.authentication(.missingToken).needsSettings)
    }

    @Test func aServerThatOffersNoAgentAndOneThatIsNotIsolatedAreToldApart() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.panel.selectBackend(.remote(setup.agentID))
        setup.connector.answer { $0.reject(status: 404) }
        #expect(await setup.ask("Hi"))
        #expect(setup.failures.last == .remoteLink(.notOffered))
        setup.connector.serve(ScriptedACPAgent([]), permissions: false, excludedFolders: false)
        #expect(await setup.ask("Hi again"))
        #expect(setup.failures.last == .remoteLink(.notIsolated))
        #expect(await eventually { setup.panel.remoteConnection.status == .refused(.notIsolated) })
        // Neither of them is tried again by itself.
        #expect(setup.connector.requests.count == 2)
    }

    @Test func aTokenThatIsRevokedWhileTheConversationIsOpenEndsItAndSaysWhy() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let socket = setup.connector.serve(ScriptedACPAgent([[.text("Fine.")]]))
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Hi"))
        socket.serverClose(code: ACPRemoteCloseCode.unauthorized)
        #expect(
            await eventually {
                setup.panel.remoteConnection.status == .refused(.authentication(.rejected(status: 401)))
            })
        #expect(await eventually { setup.failures.contains(.remoteLink(.sessionEnded)) })
        // Nothing connects by itself.
        #expect(setup.connector.requests.count == 1)
    }

    @Test func anInvalidAddressInTheSettingsIsReportedWithoutConnecting() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.settings.updateSettings(for: nil) { $0.remoteAgents[0].address = "http://example.com/acp" }
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Hi"))
        #expect(setup.failures == [.remoteLink(.invalidAddress(.insecure))])
        #expect(setup.connector.requests.isEmpty)
    }

    // MARK: Waiting for the server

    @Test func aMessageWaitsForTheServerAndShowsTheTriesUntilItAnswers() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.connector.failToConnect()
        setup.connector.serve(ScriptedACPAgent([[.text("Back again.")]]))
        setup.panel.selectBackend(.remote(setup.agentID))
        setup.panel.draft = "Hi"
        setup.panel.send()
        #expect(
            await eventually {
                if case .reconnecting(let attempt, _, .unreachable) = setup.panel.remoteConnection.status {
                    attempt == 1
                } else {
                    false
                }
            })
        #expect(setup.panel.isRunning)
        #expect(setup.failures.isEmpty)
        await setup.sleeper.releaseTryPause()
        #expect(await eventually { !setup.panel.isRunning })
        #expect(setup.answers == ["Back again."])
        #expect(await eventually { setup.panel.remoteConnection.status == .connected })
        #expect(setup.connector.requests.count == 2)
    }

    @Test func aMessageThatWaitsForTheServerCanBeCancelledAndNothingConnectsAfterIt() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.connector.failToConnect()
        setup.panel.selectBackend(.remote(setup.agentID))
        setup.panel.draft = "Hi"
        setup.panel.send()
        #expect(
            await eventually {
                if case .reconnecting = setup.panel.remoteConnection.status { true } else { false }
            })
        setup.panel.cancel()
        #expect(await eventually { !setup.panel.isRunning })
        #expect(await eventually { setup.panel.remoteConnection.status == .idle })
        #expect(setup.failures.isEmpty)
        #expect(setup.connector.requests.count == 1)
    }
}
