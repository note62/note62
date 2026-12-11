import Foundation
import Testing
import VaultKit

@testable import AgentKit

private let files = [
    "Plan.md": "# Plan\n\nThe first draft.\n",
    "Secret/Diary.md": "# Diary\n\nprivate text\n",
    "Locked.md.n62lock": "N62LOCK 1\n{}\nAAAA\n",
]

private func ok(_ chunks: [String]) -> MockTransport.Step { .response(status: 200, chunks: chunks) }

@Suite("Ollama endpoint")
struct OllamaEndpointTests {
    @Test func onlyLoopbackIsAccepted() {
        for text in ["http://127.0.0.1:11434", "http://localhost:11434", "https://localhost", "http://[::1]:11434"] {
            #expect(ProviderCatalog.isValidOllamaEndpoint(URL(string: text)!), "\(text)")
        }
        for text in [
            "https://ollama.example.com", "http://192.168.1.5:11434", "http://0.0.0.0:11434", "ftp://127.0.0.1",
            "http://user:pw@127.0.0.1", "http://127.0.0.1/?a=b", "http://127.0.0.1/#x", "http://127.1",
        ] {
            #expect(!ProviderCatalog.isValidOllamaEndpoint(URL(string: text)!), "\(text)")
        }
    }
}

@Suite("Provider catalog")
struct ProviderCatalogTests {
    @Test func listsAllProvidersWithModelsAndDefaults() {
        #expect(ProviderCatalog.all == [.anthropic, .openAI, .gemini, .ollama])
        for kind in ProviderCatalog.all {
            #expect(!kind.displayName.isEmpty)
            #expect(kind.knownModels.contains(kind.defaultModel))
            #expect(!kind.apiKeyAccount.isEmpty)
        }
        #expect(ProviderKind.ollama.requiresAPIKey == false)
        #expect(ProviderKind.allCases.filter(\.isLocal) == [.ollama])
        // The brand carries no translatable text: the settings add the localized "local" label.
        #expect(ProviderKind.ollama.displayName == "Ollama")
        #expect(ProviderKind.allCases.filter(\.requiresAPIKey).count == 3)
        // The accounts of the keys must not collide.
        #expect(Set(ProviderKind.allCases.map(\.apiKeyAccount)).count == ProviderKind.allCases.count)
    }

    @Test func providerIDsMatchTheKinds() {
        for kind in ProviderKind.allCases {
            let provider = ProviderCatalog.makeProvider(ProviderSettings(kind: kind), secrets: InMemorySecretStore())
            #expect(provider.id == (kind == .anthropic ? "anthropic" : kind.rawValue))
        }
    }

    @Test func settingsRoundTripThroughJSON() throws {
        let settings = ProviderSettings(kind: .openAI, model: "gpt-4o", baseURL: nil)
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(ProviderSettings.self, from: data) == settings)
    }

    @Test func emptyModelMeansTheDefault() async throws {
        let transport = MockTransport([ok(ChatStream.text(["x"]))])
        let provider = ProviderCatalog.makeProvider(
            ProviderSettings(kind: .openAI, model: ""), secrets: InMemorySecretStore(["openai-api-key": testKey]),
            transport: transport)
        let request = ProviderRequest(
            system: "", messages: [AgentMessage(role: .user, text: "Hi")], tools: [], maxOutputTokens: 5)
        _ = try await collect(provider.respond(to: request))
        let sent = try #require(transport.requests.first)
        #expect(JSONValue.parse(sent.body)?["model"]?.stringValue == ProviderKind.openAI.defaultModel)
    }

    @Test func claudeThroughTheCatalogUsesItsEndpoint() async throws {
        let transport = MockTransport([ok(Stream.text(["x"]))])
        let provider = ProviderCatalog.makeProvider(
            ProviderSettings(kind: .anthropic, model: "claude-test"),
            secrets: InMemorySecretStore(["anthropic-api-key": testKey]), transport: transport)
        let request = ProviderRequest(
            system: "", messages: [AgentMessage(role: .user, text: "Hi")], tools: [], maxOutputTokens: 5)
        _ = try await collect(provider.respond(to: request))
        #expect(transport.requests.first?.url.absoluteString == "https://api.anthropic.com/v1/messages")
    }
}

@Suite("Ollama model list")
struct OllamaModelListTests {
    @Test func listsInstalledModelsSorted() async throws {
        let body =
            #"{"object":"list","data":[{"id":"qwen3:8b","object":"model"},{"id":"llama3.1:latest","object":"model"}]}"#
        let transport = MockTransport([ok([body])])
        let models = try await ProviderCatalog.installedOllamaModels(transport: transport)
        #expect(models == ["llama3.1:latest", "qwen3:8b"])
        let sent = try #require(transport.requests.first)
        #expect(sent.url.absoluteString == "http://127.0.0.1:11434/v1/models")
        #expect(sent.method == "GET")
    }

    @Test func refusesPlainHTTPOutsideLoopbackWithoutSending() async {
        let transport = MockTransport([ok(["{}"])])
        do {
            _ = try await ProviderCatalog.installedOllamaModels(
                baseURL: URL(string: "http://192.168.1.5:11434")!, transport: transport)
            Issue.record("expected an error")
        } catch {
            #expect(error as? AgentError == .insecureEndpoint)
        }
        #expect(transport.requests.isEmpty)
    }

    @Test func redirectAndServerErrorsAreErrors() async {
        for status in [307, 500] {
            let transport = MockTransport([
                .response(status: status, headers: ["Location": "http://evil.example"], chunks: [""])
            ])
            do {
                _ = try await ProviderCatalog.installedOllamaModels(transport: transport)
                Issue.record("expected an error")
            } catch {
                guard case .api(let code, _, _, _)? = error as? AgentError else {
                    Issue.record("unexpected \(error)")
                    return
                }
                #expect(code == status)
            }
            #expect(transport.requests.count == 1)
        }
    }

    @Test func badListIsMalformed() async {
        let transport = MockTransport([ok([#"{"models":[]}"#])])
        do {
            _ = try await ProviderCatalog.installedOllamaModels(transport: transport)
            Issue.record("expected an error")
        } catch {
            guard case .malformedResponse? = error as? AgentError else {
                Issue.record("unexpected \(error)")
                return
            }
        }
    }
}

/// The agent loop behaves the same over every provider: tools, proposals, excluded folders, locked notes.
@Suite("Other providers in the agent loop")
struct OtherProvidersSessionTests {
    private func env() async throws -> Env {
        try await Env(files: files, excluded: ["Secret"])
    }

    private func proposeEdit(_ kind: ProviderKind) -> [MockTransport.Step] {
        let args = #"{"path":"Plan.md","old_text":"first draft","new_text":"final text","summary":"Polish"}"#
        let first: [String]
        let second: [String]
        switch kind {
        case .gemini:
            first = GeminiStream.functionCall(name: "propose_edit", args: args)
            second = GeminiStream.text(["I suggested a change."])
        default:
            first = ChatStream.toolCall(
                id: "call_1", name: "propose_edit", arguments: [String(args.prefix(20)), String(args.dropFirst(20))])
            second = ChatStream.text(["I suggested a change."])
        }
        return [ok(first), ok(second)]
    }

    @Test(arguments: [ProviderKind.openAI, .gemini, .ollama])
    func proposalComesAsAnEventAndNothingIsWritten(kind: ProviderKind) async throws {
        let env = try await env()
        let transport = MockTransport(proposeEdit(kind))
        let session = env.session(provider: chatProvider(kind, transport, key: kind == .ollama ? nil : testKey))
        let events = try await collect(await session.send("Polish the plan"))

        let proposal = try #require(
            events.compactMap { if case .proposal(let found) = $0 { found } else { nil } }.first)
        #expect(proposal.path == "Plan.md")
        #expect(try env.read("Plan.md") == "# Plan\n\nThe first draft.\n")
        #expect(events.last == .finished(.endTurn))
        try await session.proposals.approve(id: proposal.id)
        #expect(try env.read("Plan.md") == "# Plan\n\nThe final text.\n")
        #expect(transport.requests.count == 2)
    }

    @Test(arguments: [ProviderKind.openAI, .gemini, .ollama])
    func excludedAndLockedNotesAreNotReadByTools(kind: ProviderKind) async throws {
        let env = try await env()
        for path in ["Secret/Diary.md", "Locked.md.n62lock"] {
            let args = #"{"path":"\#(path)"}"#
            let first =
                kind == .gemini
                ? GeminiStream.functionCall(name: "read_note", args: args)
                : ChatStream.toolCall(id: "call_1", name: "read_note", arguments: [args])
            let second = kind == .gemini ? GeminiStream.text(["no"]) : ChatStream.text(["no"])
            let transport = MockTransport([ok(first), ok(second)])
            let session = env.session(provider: chatProvider(kind, transport, key: kind == .ollama ? nil : testKey))
            let events = try await collect(await session.send("Read it"))

            #expect(events.contains(.toolCallFinished(name: "read_note", isError: true)))
            // What went back to the model carries no content of the note.
            let second2 = String(bytes: transport.requests[1].body, encoding: .utf8) ?? ""
            #expect(!second2.contains("private text"))
            #expect(!second2.contains("N62LOCK"))
        }
    }

    @Test(arguments: [ProviderKind.openAI, .gemini])
    func contextOfLockedAndExcludedNotesNeverReachesTheModel(kind: ProviderKind) async throws {
        let env = try await env()
        let transport = MockTransport([ok(kind == .gemini ? GeminiStream.text(["ok"]) : ChatStream.text(["ok"]))])
        let session = env.session(provider: chatProvider(kind, transport))
        let context = AgentContext(
            currentNote: "Locked.md.n62lock", selection: .init(path: "Secret/Diary.md", text: "private text"),
            attachedNotes: ["Plan.md"])
        let events = try await collect(await session.send("Hi", context: context))

        #expect(events.contains(.contextSkipped(path: "Locked.md.n62lock")))
        let sent = String(bytes: try #require(transport.requests.first).body, encoding: .utf8) ?? ""
        #expect(!sent.contains("private text"))
        #expect(!sent.contains("N62LOCK"))
        #expect(sent.contains("The first draft."))
    }
}
