import AgentKit
import Foundation
import IntelligenceKit
import VaultKit

/// Why a turn failed, for the panel to word in the language of the app. The details come from `AgentError`, whose
/// messages never contain the API key.
public enum AgentFailure: Equatable, Sendable {
    case missingAPIKey
    case network(String)
    case api(status: Int, message: String)
    case contextTooLarge
    case toolRoundLimit(Int)
    /// The build is sandboxed (Mac App Store): local agents cannot be started (ADR 0004).
    case acpSandboxed
    /// The chosen ACP agent is not in the settings any more.
    case acpAgentMissing
    /// The agent could not be started (not found, not executable).
    case acpLaunch(String)
    /// The agent exited or the connection broke; the text is the end of its error output when it had one.
    case acpDisconnected(String)
    /// A remote agent cannot be reached or used, or its connection broke (docs/08, "Vzdálení agenti").
    case remoteLink(RemoteAgentIssue)
    /// A quick action could not make a proposal (nothing selected in the note, no change, text too long).
    case quickAction(QuickActionError)
    /// The note is locked, excluded from the agent or cannot be read.
    case noteNotAvailable
    /// An attachment cannot go to the agent (a limit, a protected file, a type it does not take); the text is the reason
    /// in the language of the app.
    case attachment(String)
    case other(String)

    /// Whether sending the same message again can help: not for what only a change of the settings or of the
    /// message fixes, and not for the failures of quick actions (they have no message to send again).
    var allowsRetry: Bool {
        switch self {
        case .missingAPIKey, .network, .api, .acpLaunch, .acpDisconnected, .other: true
        case .remoteLink(let issue): issue.allowsRetry
        case .contextTooLarge, .toolRoundLimit, .acpSandboxed, .acpAgentMissing, .quickAction, .noteNotAvailable,
            .attachment:
            false
        }
    }

    init(_ error: any Error) {
        if let error = error as? QuickActionError {
            self = .quickAction(error)
            return
        }
        if case .notAllowed? = error as? ProposalError {
            self = .noteNotAvailable
            return
        }
        switch error as? AgentError {
        case .missingAPIKey?: self = .missingAPIKey
        case .network(let message)?: self = .network(message)
        case .api(let status, _, let message, _)?: self = .api(status: status, message: message)
        case .contextTooLarge?: self = .contextTooLarge
        case .toolRoundLimit(let rounds)?: self = .toolRoundLimit(rounds)
        case .attachment(let problem)?: self = .attachment(AgentAttachmentText.message(problem))
        case .malformedResponse(let detail)?: self = .other(String(localized: "Unexpected response: \(detail)"))
        case .secretStore(let detail)?: self = .other(String(localized: "The Keychain is not available: \(detail)"))
        case .turnInProgress?: self = .other(String(localized: "The previous request is still running."))
        case .insecureEndpoint?: self = .other(String(localized: "The endpoint must use HTTPS."))
        case .cancelled?: self = .other(String(localized: "Cancelled."))
        case nil: self = .other((error as NSError).localizedDescription)
        }
    }
}

/// Something the panel tells the user that is not an answer.
public enum AgentNotice: Equatable, Sendable {
    /// The turn was cancelled; what had arrived stays on screen.
    case cancelled
    /// The answer stopped at the output limit.
    case outputLimit
    /// The model declined to answer.
    case refusal
    /// The excluded folders changed, so the conversation started again (its text could contain what is excluded now).
    case foldersChanged
    /// A note was protected with a password, so the conversation started again (its text could contain the note).
    case notesProtected
    /// The permission level changed, so the conversation started again. No longer made (there are no levels any more),
    /// but conversations saved earlier may hold it.
    case permissionChanged
    /// The person switched to another agent; the conversation goes on and the new agent gets it as context.
    case switchedTo(String)
    /// The open note could not be written, so the agent would read an older text than the editor shows; the
    /// message was not sent (the draft is still there).
    case noteNotSaved
    /// The agent stopped because it reached its limit of requests in one turn.
    case turnLimit
    /// A conversation of the history was opened for reading only: the excluded folders changed since it was saved, so
    /// the agent does not get it. The next message starts a new conversation.
    case readOnlyHistory
    /// A conversation of the history was held with an agent or provider (the name) that is not in the settings any more:
    /// it is shown for reading, and the person chooses who it goes on with.
    case recipientGone(String)
    /// An encrypted conversation of the history was opened: the agent starts with a new context and gets nothing from
    /// it, because it may quote a note that is protected now (docs/16).
    case freshAgentContext
    /// The conversation was deleted in another window while this one had it open: the message goes to a new one.
    case conversationDeleted
}

/// What goes wrong when a proposal is approved, apart from a conflict (that is the status of the proposal).
public enum ProposalProblem: Equatable, Sendable {
    /// The path is locked, ignored or excluded from the agent now.
    case notAllowed
    case writeFailed(String)
    /// The note is open in the editor with changes that could not be written (or with an unsettled conflict), so
    /// the proposal would be checked against an older text than the one on screen.
    case noteNotSaved
}

/// A note the remote agent changed or deleted while the vault changed too: the vault kept its version.
public struct AgentRemoteConflict: Equatable, Sendable {
    /// The note in the vault.
    public var path: String
    /// The note the agent's version is saved as (next to `path`, when the session ends); `nil` when the agent deleted
    /// the note, the server found no free name or the name is in a place the agent may not use.
    public var copy: String?
    /// The agent deleted the note (the only case the card says so; a missing `copy` alone does not mean a deletion).
    public var deleted: Bool

    public init(path: String, copy: String? = nil, deleted: Bool = false) {
        self.path = path
        self.copy = copy
        self.deleted = deleted
    }
}

/// One line of the conversation as the panel shows it.
public struct AgentChatEntry: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// What the user wrote, and the note the context came from (the chip).
        case user(text: String, note: String?, selectionCharacters: Int?)
        /// The streamed answer; it grows while the turn runs.
        case assistant(text: String)
        /// A message of an ACP agent outside of a turn (a warning of the agent about itself, for instance): shown
        /// muted, apart from the answer. It is not part of the answer, not kept in the history and not handed over.
        case agentNote(text: String)
        /// A tool the agent used (`read_note`, `search_notes`, ...).
        case tool(name: String, isFinished: Bool, isError: Bool)
        case proposal(EditProposal, problem: ProposalProblem?, isBusy: Bool)
        /// A note of the context was left out (locked, excluded, missing).
        case skipped(path: String)
        case failure(AgentFailure)
        case notice(AgentNotice)
        /// The plan of an ACP agent; the agent sends it whole every time, so it is replaced in place.
        case plan([AgentPlanItem])
        /// A tool call of an ACP agent (a card that changes status while the agent works).
        case toolCall(AgentToolCard)
        /// Notes that changed in the vault during the turn of a remote agent (docs/08, "Vzdálený agent v panelu").
        /// `rescan` says the watcher lost events, so there may be more.
        case externalChanges(paths: [String], rescan: Bool)
        /// Writes of a remote agent that did not go into the vault because the vault changed meanwhile: the server told
        /// the panel at the end of the turn (docs/08, "Vzdálený agent v panelu"), before the synchronization brings
        /// the copy of the agent's version.
        case remoteConflicts([AgentRemoteConflict])
    }

    public let id: Int
    public var kind: Kind
    /// What a `tool` entry does in words (set when the arguments of the call are known).
    public var step: AgentStep?
    /// The arguments of the call for the detail of the line (never the text of a note).
    public var stepInput: String?
    /// The turn ended before the call finished.
    public var isInterrupted = false
    /// What a `user` entry had attached (name, type and size only). The content is not kept: an entry restored from the
    /// history shows these as unavailable attachments (`isAttachmentAvailable`).
    public var attachments: [AgentAttachmentInfo] = []
    /// The attachments are the ones of the message as sent now, not restored from the history (their content is gone).
    public var isAttachmentAvailable = false
}

/// What the composer attaches: the open note and what is selected in it.
public struct AgentComposerContext: Equatable, Sendable {
    public var note: String?
    public var selection: AgentContext.Selection?
    /// Identifies the editor that shows `note` (a note opened again is a new one), so that a chip the user took off
    /// does not stay off for a note that was closed and opened since.
    public var noteToken: ObjectIdentifier?

    public init(note: String? = nil, selection: AgentContext.Selection? = nil, noteToken: ObjectIdentifier? = nil) {
        self.note = note
        self.selection = selection
        self.noteToken = noteToken
    }
}

/// What the panel can do right now.
public enum AgentAvailability: Equatable, Sendable {
    case ready
    /// No agent and no provider is on for this vault (a new vault starts so): the panel points to the settings.
    case noAgent
    /// An ACP agent is chosen in a sandboxed build, which cannot start it (ADR 0004).
    case acpSandboxed
    /// The chosen ACP agent was removed from the settings.
    case acpAgentMissing
    /// An agent is set up, but the panel has none it can talk to now (more agents and no default, or the provider of
    /// the panel lost its key): the panel offers to start one (#902). It never asks for an API key here.
    case notStarted
    /// The search index of the vault is not ready (the tools need it).
    case needsIndex
}
