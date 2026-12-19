import AgentKit
import Foundation

public struct QuickActionRequest: Sendable {
    public var action: QuickAction
    public var scope: QuickActionScope
    /// Vault-relative path of the note.
    public var path: String
    /// The language `translate` translates into (its name, such as "Czech").
    public var targetLanguage: String
    /// What the proposal says it does, in the language of the app.
    public var summary: String
    /// The tags the vault uses, the most used first (for `suggestTags`). The caller leaves out those of notes the
    /// agent must not see: they go to the provider of the settings.
    public var knownTags: [String]
    /// The names (without `.md`) of the other notes in the folder of the note (for `suggestTitle`).
    public var existingNames: Set<String>

    public init(
        action: QuickAction, scope: QuickActionScope, path: String, targetLanguage: String = "English",
        summary: String, knownTags: [String] = [], existingNames: Set<String> = []
    ) {
        self.action = action
        self.scope = scope
        self.path = path
        self.targetLanguage = targetLanguage
        self.summary = summary
        self.knownTags = knownTags
        self.existingNames = existingNames
    }
}

/// A name for a note that the model suggested and that was checked: a valid file name, not taken in the folder.
public struct TitleSuggestion: Sendable {
    /// The name without `.md`.
    public var name: String
}

public struct QuickActionOutcome: Sendable {
    /// The proposal that waits for approval; nothing was written.
    public var proposal: EditProposal
}

/// Runs a quick action: asks the provider of the settings and returns the answer as an edit proposal (docs/08). It
/// never writes: the proposal is approved in the panel.
public struct QuickActionRunner: Sendable {
    /// The largest text the provider is given.
    public static let inputLimit = 100_000

    private let makeProvider: @Sendable () -> (any AgentProvider)?

    /// - Parameter provider: makes the provider of the settings; `nil` when there is none.
    public init(provider: @escaping @Sendable () -> (any AgentProvider)?) {
        self.makeProvider = provider
    }

    public func run(_ request: QuickActionRequest, proposals: ProposalStore) async throws -> QuickActionOutcome {
        guard request.action.proposesText else { throw QuickActionError.unsupportedScope }
        if !request.action.worksOnSelection, case .selection = request.scope { throw QuickActionError.unsupportedScope }
        let base = try await proposals.currentText(of: request.path)
        let answer = try await answer(for: request, base: base)
        let proposed = try request.action.apply(
            answer: answer, to: base, scope: request.scope, knownTags: request.knownTags)
        let proposal = try await proposals.propose(
            path: request.path, summary: request.summary, base: base, proposed: proposed)
        return QuickActionOutcome(proposal: proposal)
    }

    /// Asks for a name for the note (`QuickAction.suggestTitle`) and checks it. The note is read the way a proposal
    /// reads it, so a locked note, an ignored one and one in a folder excluded from the agent are refused. Nothing
    /// is written: the caller shows the name and renames the note only when the person agrees.
    public func suggestTitle(_ request: QuickActionRequest, proposals: ProposalStore) async throws -> TitleSuggestion {
        guard request.action == .suggestTitle, case .note = request.scope else {
            throw QuickActionError.unsupportedScope
        }
        let base = try await proposals.currentText(of: request.path)
        let answer = try await answer(for: request, base: base)
        try Task.checkCancellation()
        let current = TitleSuggestions.name(ofNoteAt: request.path)
        let name = try TitleSuggestions.fileName(from: answer, current: current, existing: request.existingNames)
        return TitleSuggestion(name: name)
    }

    /// The raw answer of the provider of the settings.
    private func answer(for request: QuickActionRequest, base: String) async throws -> String {
        let input = QuickAction.input(for: request.scope, in: base)
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw QuickActionError.emptyAnswer }
        guard let provider = makeProvider() else { throw QuickActionError.noProvider }
        guard input.count <= Self.inputLimit else { throw QuickActionError.inputTooLong(limit: Self.inputLimit) }
        let answer = try await generate(with: provider, request: request, input: input)
        // A cancelled run must not leave a proposal behind (the stream of a cancelled task just ends).
        try Task.checkCancellation()
        return answer
    }

    private func generate(
        with provider: any AgentProvider, request: QuickActionRequest, input: String
    ) async throws -> String {
        let providerRequest = ProviderRequest(
            system: request.action.instructions(
                targetLanguage: request.targetLanguage, knownTags: request.knownTags),
            messages: [AgentMessage(role: .user, text: input)], tools: [], maxOutputTokens: 4096)
        for try await event in provider.respond(to: providerRequest) {
            if case .completed(let response) = event {
                switch response.stopReason {
                case .maxTokens: throw QuickActionError.outputTooLong
                case .refusal: throw QuickActionError.refused
                default: return response.message.text
                }
            }
        }
        // A cancelled task ends the stream without an error; that is a cancellation, not an empty answer.
        try Task.checkCancellation()
        throw QuickActionError.emptyAnswer
    }
}
