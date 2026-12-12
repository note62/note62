import Foundation
import Testing

@testable import AgentKit

@Suite("Model and effort")
struct AgentEffortTests {
    private let request = ProviderRequest(
        system: "", messages: [AgentMessage(role: .user, text: "Hi")], tools: [], maxOutputTokens: 100)

    @Test func theLevelsDependOnTheModel() {
        #expect(ProviderKind.anthropic.efforts(ofModel: "claude-opus-5-5") == AgentEffort.allCases)
        #expect(ProviderKind.anthropic.efforts(ofModel: "claude-sonnet-4-6") == [.low, .medium, .high, .max])
        #expect(ProviderKind.anthropic.efforts(ofModel: "claude-haiku-4-5").isEmpty)
        #expect(ProviderKind.anthropic.efforts(ofModel: "claude-opus-4-5-20251101") == [.low, .medium, .high])
        // Older Claude generations and IDs of an unknown shape get no effort (the API would answer 400).
        for old in [
            "claude-opus-4-1", "claude-opus-4-1-20250805", "claude-opus-4-20250514", "claude-sonnet-4-20250514",
            "claude-sonnet-4-5", "claude-3-7-sonnet-latest", "claude-3-5-haiku-latest", "claude-future",
        ] {
            #expect(ProviderKind.anthropic.efforts(ofModel: old).isEmpty, "\(old)")
        }
        // The documented generations, also with no minor version: Fable and Mythos have all five levels.
        for id in ["claude-fable-5-2", "claude-fable-5", "claude-mythos-5-2", "claude-opus-5", "claude-sonnet-5"] {
            #expect(ProviderKind.anthropic.efforts(ofModel: id) == AgentEffort.allCases, "\(id)")
        }
        #expect(ProviderKind.anthropic.efforts(ofModel: "claude-opus-4-8") == AgentEffort.allCases)
        #expect(ProviderKind.anthropic.efforts(ofModel: "claude-sonnet-4-7").isEmpty)
        #expect(ProviderKind.openAI.efforts(ofModel: "gpt-5-chat-latest").isEmpty)
        #expect(ProviderKind.openAI.efforts(ofModel: "gpt-5.1-chat-latest").isEmpty)
        #expect(ProviderKind.openAI.efforts(ofModel: "o1") == [.low, .medium, .high])
        #expect(ProviderKind.openAI.efforts(ofModel: "o1-mini").isEmpty)
        #expect(ProviderKind.openAI.efforts(ofModel: "o1-preview").isEmpty)
        #expect(ProviderKind.openAI.efforts(ofModel: "gpt-5") == [.low, .medium, .high])
        #expect(ProviderKind.openAI.efforts(ofModel: "gpt-4.1").isEmpty)
        #expect(ProviderKind.gemini.efforts(ofModel: "gemini-2.5-pro") == [.low, .medium, .high])
        #expect(ProviderKind.gemini.efforts(ofModel: "gemini-2.5-flash-lite").isEmpty)
        #expect(ProviderKind.ollama.efforts(ofModel: "llama3.1").isEmpty)
    }

    @Test func anUnsupportedLevelFallsToTheNearestOne() {
        #expect(AgentEffort.max.nearest(in: [.low, .medium, .high]) == .high)
        #expect(AgentEffort.xhigh.nearest(in: [.low, .medium, .high, .max]) == .high)
        #expect(AgentEffort.low.nearest(in: []) == nil)
    }

    @Test func theModelListHasTheModelOfTheSettingsToo() {
        let options = ProviderKind.openAI.modelOptions(including: "my-model")
        #expect(options.map(\.id).contains("my-model"))
        #expect(options.map(\.id).contains("gpt-4.1"))
    }

    @Test func claudeGetsOutputConfigEffort() {
        let body = ClaudeProvider.body(for: request, model: "claude-opus-5-5", effort: .high)
        #expect(body["output_config"]?["effort"]?.stringValue == "high")
        #expect(ClaudeProvider.body(for: request, model: "claude-opus-5-5")["output_config"] == nil)
    }

    @Test func openAIGetsReasoningEffort() {
        let configuration = OpenAICompatibleConfiguration.openAI(model: "gpt-5", effort: .medium)
        let body = OpenAICompatibleProvider.body(for: request, configuration: configuration)
        #expect(body["reasoning_effort"]?.stringValue == "medium")
        // The reasoning tokens count against the limit, so the answer keeps its room (as with Gemini).
        #expect(body["max_completion_tokens"]?.intValue == 100 + 8192)
        let plain = OpenAICompatibleProvider.body(
            for: request, configuration: .openAI(model: "gpt-4.1"))
        #expect(plain["max_completion_tokens"]?.intValue == 100)
    }

    @Test func geminiGetsAThinkingBudget() {
        let body = GeminiProvider.body(for: request, signatures: GeminiSignatures(), effort: .low)
        #expect(body["generationConfig"]?["thinkingConfig"]?["thinkingBudget"]?.intValue == 1024)
        // The thinking budget is added to the output limit, so the answer keeps its room.
        #expect(body["generationConfig"]?["maxOutputTokens"]?.intValue == 100 + 1024)
    }

    @Test func aLevelTheModelDoesNotSupportIsNotSent() {
        let provider = ProviderCatalog.makeProvider(
            ProviderSettings(kind: .anthropic, model: "claude-haiku-4-5", effort: .high),
            secrets: InMemorySecretStore())
        #expect((provider as? ClaudeProvider)?.configuration.effort == nil)
        let supported = ProviderCatalog.makeProvider(
            ProviderSettings(kind: .anthropic, model: "claude-opus-5-5", effort: .high), secrets: InMemorySecretStore())
        #expect((supported as? ClaudeProvider)?.configuration.effort == .high)
    }

    @Test func theDefaultLevelIsTheOneTheProviderUsesAndIsAlwaysSent() {
        #expect(ProviderKind.anthropic.resolvedEffort(stored: nil, model: "claude-sonnet-5-5") == .high)
        #expect(ProviderKind.anthropic.resolvedEffort(stored: nil, model: "claude-opus-5-5") == .medium)
        #expect(ProviderKind.anthropic.resolvedEffort(stored: .xhigh, model: "claude-sonnet-4-6") == .high)
        #expect(ProviderKind.anthropic.resolvedEffort(stored: .high, model: "claude-haiku-4-5") == nil)
        #expect(ProviderKind.openAI.resolvedEffort(stored: nil, model: "gpt-5") == .medium)
    }
}
