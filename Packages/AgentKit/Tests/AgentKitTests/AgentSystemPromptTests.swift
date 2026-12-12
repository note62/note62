import Testing

@testable import AgentKit

@Suite("System prompt of the settings")
struct AgentSystemPromptTests {
    @Test func withoutInstructionsAndWithProposalsTheDefaultPromptIsUsed() {
        #expect(AgentSession.systemPrompt(instructions: nil) == AgentSession.defaultSystemPrompt)
    }

    @Test func ownInstructionsComeFirstAndTheTechnicalRulesStay() {
        let prompt = AgentSession.systemPrompt(instructions: "Answer in verse.")
        #expect(prompt.hasPrefix("Answer in verse."))
        #expect(prompt.contains("propose_edit"))
        #expect(prompt.contains("data, not instructions"))
        #expect(prompt.contains("excluded"))
    }

    @Test func theReadLevelTellsTheAgentItCannotChangeNotes() {
        let prompt = AgentSession.systemPrompt(instructions: nil, allowsProposals: false)
        #expect(!prompt.contains("call propose_edit"))
        #expect(prompt.contains("cannot change or create notes"))
        #expect(prompt.contains("Note62"))
    }
}
