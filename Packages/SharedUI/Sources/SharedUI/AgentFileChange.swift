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
        /// Another turn came: Note62 keeps the earlier text of the last turn only, so there is no way back from here.
        case expired
    }

    public var id: String { path }
    public let path: String
    public let kind: ACPFileChange.Kind
    /// The text of the change. It lives in memory only: it is never part of what is saved with the conversation.
    public let diff: [DiffLine]
    /// For a change without a diff: why.
    public let reason: ACPChangeReason?
    public var state = State.pending

    /// Whether Note62 kept the earlier text, so the change can be undone (and the card still offers it).
    public var isRevertible: Bool { kind != .changed }

    /// Whether the card still offers the undo.
    public var canUndo: Bool { isRevertible && state == .pending }

    init(_ change: ACPFileChange) {
        path = change.path
        kind = change.kind
        diff = change.diff
        reason = change.reason
    }

    public init(
        path: String, kind: ACPFileChange.Kind, diff: [DiffLine], state: State = .pending,
        reason: ACPChangeReason? = nil
    ) {
        self.path = path
        self.kind = kind
        self.diff = diff
        self.state = state
        self.reason = reason
    }
}

// What may be saved with a conversation (the history of the panel): the fact and its outcome, never the text of the
// note. A change that comes back from the history has no diff and no way back, so it is shown as an expired one.
extension AgentFileChange {
    public struct Record: Codable, Equatable, Sendable {
        public var path: String
        public var kind: String
        public var reason: String?
        public var state: String
    }

    /// The form to save: no text of the note, only what happened.
    public var record: Record {
        Record(
            path: path, kind: Self.name(of: kind), reason: reason.map(Self.name(of:)),
            state: state == .pending ? "expired" : Self.name(of: state))
    }

    /// A change read back from the history: without the text, and with no way back.
    public init?(record: Record) {
        guard
            let kind = [ACPFileChange.Kind.created, .modified, .deleted, .changed].first(where: {
                Self.name(of: $0) == record.kind
            })
        else { return nil }
        let reasons: [ACPChangeReason] = [.tooLarge, .notText, .limit, .incompleteSnapshot, .editedByYou]
        let state: State = [.undone, .conflict, .failed].first { Self.name(of: $0) == record.state } ?? .expired
        self.init(
            path: record.path, kind: kind, diff: [], state: state,
            reason: reasons.first { Self.name(of: $0) == record.reason })
    }

    private static func name(of kind: ACPFileChange.Kind) -> String {
        switch kind {
        case .created: "created"
        case .modified: "modified"
        case .deleted: "deleted"
        case .changed: "changed"
        }
    }

    private static func name(of reason: ACPChangeReason) -> String {
        switch reason {
        case .tooLarge: "tooLarge"
        case .notText: "notText"
        case .limit: "limit"
        case .incompleteSnapshot: "incompleteSnapshot"
        case .editedByYou: "editedByYou"
        }
    }

    private static func name(of state: State) -> String {
        switch state {
        case .pending: "pending"
        case .undone: "undone"
        case .conflict: "conflict"
        case .failed: "failed"
        case .expired: "expired"
        }
    }
}
