import AgentKit
import Foundation

/// "Apple (on this device)" as a provider of AgentKit: no key, nothing leaves the device. The model is small and has
/// no tool calling here, so the tools of the request are not offered to it and it only answers in text.
public struct OnDeviceProvider: AgentProvider {
    public static let providerID = "apple-on-device"

    public let model: any OnDeviceModel

    public init(model: any OnDeviceModel) {
        self.model = model
    }

    public var id: String { Self.providerID }

    public func respond(to request: ProviderRequest) -> AsyncThrowingStream<ProviderEvent, any Error> {
        let model = model
        let (instructions, prompt) = Self.compose(request)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if case .unavailable(let reason) = model.availability { throw OnDeviceError.unavailable(reason) }
                    var text = ""
                    for try await snapshot in model.respond(instructions: instructions, prompt: prompt) {
                        try Task.checkCancellation()
                        // Snapshots grow; one that does not continue the text only replaces it.
                        if snapshot.hasPrefix(text) {
                            let delta = String(snapshot.dropFirst(text.count))
                            if !delta.isEmpty { continuation.yield(.textDelta(delta)) }
                        }
                        text = snapshot
                    }
                    let message = AgentMessage(role: .assistant, text: text)
                    let response = ProviderResponse(message: message, stopReason: .endTurn, usage: TokenUsage())
                    continuation.yield(.completed(response))
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: AgentError.cancelled)
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The system prompt becomes the instructions; the conversation becomes one prompt (the framework session is
    /// made per request).
    static func compose(_ request: ProviderRequest) -> (instructions: String, prompt: String) {
        let turns = request.messages.filter { !$0.text.isEmpty }
        if turns.count == 1, let only = turns.first, only.role == .user { return (request.system, only.text) }
        let prompt = turns.map { message in
            (message.role == .user ? "User: " : "Assistant: ") + message.text
        }.joined(separator: "\n\n")
        return (request.system, prompt)
    }
}
