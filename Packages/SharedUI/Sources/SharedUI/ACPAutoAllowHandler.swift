import AgentKit
import Foundation

// Full access (docs/08, "Plný přístup"): the person decided that an agent works as in a terminal, so Note62 answers
// its permission requests itself instead of showing a card for each of them. The step is still in the list of steps
// (it comes from the agent's `tool_call`, not from the request).

/// Answers `session/request_permission` with the option of the agent that allows the call: "always" when it offers
/// one, else "once". A request without such an option (an agent that offers only a refusal) goes to the person, so
/// that it is never answered silently against what the agent wants.
final class ACPAutoAllowHandler: ACPPermissionHandler, @unchecked Sendable {
    private let inner: any ACPPermissionHandler

    /// - Parameter inner: answers what cannot be allowed (the card of the panel).
    init(inner: any ACPPermissionHandler) {
        self.inner = inner
    }

    func decide(_ request: ACPPermissionRequest) async -> ACPPermissionDecision {
        guard let option = Self.allowOption(in: request) else { return await inner.decide(request) }
        return .selected(optionID: option.id)
    }

    /// The option that allows the call: `allow_always` first, `allow_once` otherwise.
    static func allowOption(in request: ACPPermissionRequest) -> ACPPermissionOption? {
        request.options.first { $0.kind == .allowAlways } ?? request.options.first { $0.kind == .allowOnce }
    }
}
