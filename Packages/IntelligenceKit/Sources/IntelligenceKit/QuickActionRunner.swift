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
    /// agent must not see: they go to the model, and to the provider of the settings when the device cannot do it.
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

/// Why the action did not run on the device (the app words it).
public enum QuickActionFallback: Sendable, Hashable {
    case onDeviceUnavailable(OnDeviceUnavailableReason)
    /// The model of the device does not handle the language of the app.
    case languageNotSupported
    /// The text does not fit in the context window of the model of the device.
    case inputTooLong(limit: Int)
}

/// A name for a note that the model suggested and that was checked: a valid file name, not taken in the folder.
public struct TitleSuggestion: Sendable {
    /// The name without `.md`.
    public var name: String
    public var usedOnDevice: Bool
    /// Set when the configured provider did the work instead of the model of the device.
    public var fallback: QuickActionFallback?
}

public struct QuickActionOutcome: Sendable {
    /// The proposal that waits for approval; nothing was written.
    public var proposal: EditProposal
    public var usedOnDevice: Bool
    /// Set when the configured provider did the work instead of the model of the device.
    public var fallback: QuickActionFallback?
}

/// Runs a quick action: asks the model of the device, or the provider of the settings when the device cannot, and
/// returns the answer as an edit proposal (docs/08). It never writes: the proposal is approved in the panel.
public struct QuickActionRunner: Sendable {
    /// The largest text a configured provider is given (the model of the device has its own limit).
    public static let fallbackInputLimit = 100_000

    private let onDevice: any OnDeviceModel
    private let fallback: @Sendable () -> (any AgentProvider)?
    private let locale: Locale

    /// - Parameters:
    ///   - fallback: makes the provider of the settings; `nil` when there is none.
    ///   - locale: the language of the app, to check that the model of the device handles it.
    public init(
        onDevice: any OnDeviceModel, fallback: @escaping @Sendable () -> (any AgentProvider)?,
        locale: Locale = .current
    ) {
        self.onDevice = onDevice
        self.fallback = fallback
        self.locale = locale
    }

    /// What decides the provider before any text is read: availability and language.
    public func fallbackReason() -> QuickActionFallback? {
        if case .unavailable(let reason) = onDevice.availability { return .onDeviceUnavailable(reason) }
        if !onDevice.supports(locale: locale) { return .languageNotSupported }
        return nil
    }

    public func run(_ request: QuickActionRequest, proposals: ProposalStore) async throws -> QuickActionOutcome {
        guard request.action.proposesText else { throw QuickActionError.unsupportedScope }
        if !request.action.worksOnSelection, case .selection = request.scope { throw QuickActionError.unsupportedScope }
        let base = try await proposals.currentText(of: request.path)
        let (answer, reason) = try await answer(for: request, base: base)
        let proposed = try request.action.apply(
            answer: answer, to: base, scope: request.scope, knownTags: request.knownTags)
        let proposal = try await proposals.propose(
            path: request.path, summary: request.summary, base: base, proposed: proposed)
        return QuickActionOutcome(proposal: proposal, usedOnDevice: reason == nil, fallback: reason)
    }

    /// Asks for a name for the note (`QuickAction.suggestTitle`) and checks it. The note is read the way a proposal
    /// reads it, so a locked note, an ignored one and one in a folder excluded from the agent are refused. Nothing
    /// is written: the caller shows the name and renames the note only when the person agrees.
    public func suggestTitle(_ request: QuickActionRequest, proposals: ProposalStore) async throws -> TitleSuggestion {
        guard request.action == .suggestTitle, case .note = request.scope else {
            throw QuickActionError.unsupportedScope
        }
        let base = try await proposals.currentText(of: request.path)
        let (answer, reason) = try await answer(for: request, base: base)
        try Task.checkCancellation()
        let current = TitleSuggestions.name(ofNoteAt: request.path)
        let name = try TitleSuggestions.fileName(from: answer, current: current, existing: request.existingNames)
        return TitleSuggestion(name: name, usedOnDevice: reason == nil, fallback: reason)
    }

    /// The raw answer of the model of the device, or of the provider of the settings when the device cannot, and why
    /// the device did not do it.
    private func answer(
        for request: QuickActionRequest, base: String
    ) async throws -> (text: String, reason: QuickActionFallback?) {
        let input = QuickAction.input(for: request.scope, in: base)
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw QuickActionError.emptyAnswer }

        var reason = fallbackReason()
        if reason == nil, input.count > onDevice.maxInputCharacters {
            reason = .inputTooLong(limit: onDevice.maxInputCharacters)
        }
        var answer: String?
        if reason == nil {
            do {
                answer = try await generateOnDevice(request: request, input: input)
            } catch OnDeviceError.contextTooLarge where fallback() != nil {
                reason = .inputTooLong(limit: onDevice.maxInputCharacters)
            }
        }
        if answer == nil {
            guard let provider = fallback() else {
                switch reason {
                case .onDeviceUnavailable(let why)?: throw OnDeviceError.unavailable(why)
                case .inputTooLong(let limit)?: throw QuickActionError.inputTooLong(limit: limit)
                case .languageNotSupported?: throw QuickActionError.languageNotSupported
                default: throw OnDeviceError.unavailable(.unknown)
                }
            }
            guard input.count <= Self.fallbackInputLimit else {
                throw QuickActionError.inputTooLong(limit: Self.fallbackInputLimit)
            }
            answer = try await generate(with: provider, request: request, input: input)
        }
        // A cancelled run must not leave a proposal behind (the stream of a cancelled task just ends).
        try Task.checkCancellation()
        return (answer ?? "", reason)
    }

    /// Converting to tasks uses guided generation when the model has it: the tasks come as typed fields and are made
    /// into lines here, after they are checked. Every other case, and a model without it, asks for text.
    private func generateOnDevice(request: QuickActionRequest, input: String) async throws -> String {
        if request.action == .convertToTasks {
            let instructions = QuickAction.guidedTaskInstructions()
            do {
                if let tasks = try await onDevice.generateTasks(instructions: instructions, prompt: input) {
                    return GeneratedTasks.lines(from: tasks).joined(separator: "\n")
                }
            } catch OnDeviceError.malformedAnswer {
                // The typed answer did not decode: ask for text, as for a model without guided generation.
            }
        }
        return try await generate(with: OnDeviceProvider(model: onDevice), request: request, input: input)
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
                case .refusal: throw OnDeviceError.refused
                default: return response.message.text
                }
            }
        }
        // A cancelled task ends the stream without an error; that is a cancellation, not an empty answer.
        try Task.checkCancellation()
        throw QuickActionError.emptyAnswer
    }
}
