#if DEBUG
import AgentKit
import Foundation

/// A provider that plays a script instead of calling a model: for tests, previews and screenshots (debug builds
/// only, a release build does not contain it). It never opens
/// a connection and never reads a key.
///
/// Every request of the conversation takes the next scripted answer, so a script lists the answers of the model
/// in order (an answer with a tool call is followed by the one the model gives after the tool result).
public final class ScriptedAgentProvider: AgentProvider, @unchecked Sendable {
    public enum Step: Sendable {
        /// A piece of the answer text.
        case text(String)
        /// A tool call; the answer then stops for tools.
        case tool(name: String, input: JSONValue)
        /// The limits the API reports with the answer (the headers of a real one).
        case quota(AgentQuotaUpdate)
        /// Waits until the request is cancelled.
        case hang
        /// The request fails.
        case fail(AgentError)
    }

    public let id = "scripted"
    private let lock = NSLock()
    private var answers: [[Step]]
    private var received: [ProviderRequest] = []
    private let delay: Duration

    /// - Parameters:
    ///   - answers: the steps of each request, in order.
    ///   - delay: the pause between the steps (screenshots show the text arriving; tests use none).
    public init(_ answers: [[Step]], delay: Duration = .zero) {
        self.answers = answers
        self.delay = delay
    }

    /// The requests the agent sent so far.
    public var requests: [ProviderRequest] { lock.withLock { received } }

    public func respond(to request: ProviderRequest) -> AsyncThrowingStream<ProviderEvent, any Error> {
        let steps: [Step]? = lock.withLock {
            received.append(request)
            return answers.isEmpty ? nil : answers.removeFirst()
        }
        let delay = delay
        return AsyncThrowingStream { continuation in
            let task = Task {
                guard let steps else {
                    continuation.finish(throwing: AgentError.network("The script has no more answers."))
                    return
                }
                do {
                    continuation.yield(.completed(try await Self.play(steps, delay: delay, into: continuation)))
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

    private static func play(
        _ steps: [Step], delay: Duration, into continuation: AsyncThrowingStream<ProviderEvent, any Error>.Continuation
    ) async throws -> ProviderResponse {
        var text = ""
        var content: [ContentBlock] = []
        var toolCount = 0
        var quota = AgentQuotaUpdate()
        for step in steps {
            try Task.checkCancellation()
            if delay != .zero { try await Task.sleep(for: delay) }
            switch step {
            case .text(let piece):
                text += piece
                continuation.yield(.textDelta(piece))
            case .tool(let name, let input):
                if !text.isEmpty {
                    content.append(.text(text))
                    text = ""
                }
                toolCount += 1
                let callID = "toolu_script_\(toolCount)"
                continuation.yield(.toolUseStarted(id: callID, name: name))
                content.append(.toolUse(id: callID, name: name, input: input))
            case .quota(let update):
                quota = update
            case .hang:
                try await Task.sleep(for: .seconds(3600))
            case .fail(let error):
                throw error
            }
        }
        if !text.isEmpty { content.append(.text(text)) }
        let characters = content.reduce(0) { $0 + $1.approximateLength }
        let usage = TokenUsage(inputTokens: 120 + 40 * toolCount, outputTokens: max(1, characters / 4))
        return ProviderResponse(
            message: AgentMessage(role: .assistant, content: content),
            stopReason: toolCount > 0 ? .toolUse : .endTurn, usage: usage, quota: quota)
    }
}

extension ContentBlock {
    fileprivate var approximateLength: Int {
        switch self {
        case .text(let text): text.count
        case .toolUse(_, let name, let input): name.count + input.text.count
        case .toolResult(_, let content, _): content.count
        case .image, .document: 0
        }
    }
}
#endif
