import AgentKit
import Foundation
import VaultKit

/// A note the agent changed with its own tools, outside ACP, as the panel shows it: the diff against the text before the
/// turn and the way back (docs/08, "Zápis mimo Note62").
public struct AgentFileChange: Equatable, Sendable, Identifiable {
    public enum State: Equatable, Sendable {
        case pending
        /// The note is as it was before the turn.
        case undone
        /// The note changed again since (the person edited it, or the agent went on): nothing was undone.
        case conflict
        /// The change could not be undone.
        case failed
    }

    public var id: String { path }
    public let path: String
    public let kind: ACPFileChange.Kind
    public let diff: [DiffLine]
    public var state = State.pending

    /// Whether Note62 kept the earlier text, so the change can be undone.
    public var isRevertible: Bool { kind != .changed }

    init(_ change: ACPFileChange) {
        path = change.path
        kind = change.kind
        diff = change.diff
    }

    public init(path: String, kind: ACPFileChange.Kind, diff: [DiffLine], state: State = .pending) {
        self.path = path
        self.kind = kind
        self.diff = diff
        self.state = state
    }
}
