import AgentKit
import Foundation

/// One saved conversation of the agent panel, the content of a file in the history folder (docs/08, "Historie
/// konverzací"). The format is versioned: a file of a newer version is left alone and not shown.
///
/// What is saved is what the panel shows and may show: the messages, the answers, the steps of the agent in the form
/// the panel draws them (a step of a protected note has no name and no detail), the proposals of changes and the notes
/// of the conversation. Not saved: the errors (they can name anything), the questions for permission, the arguments
/// and the raw output of the tools.
struct ConversationRecord: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version = ConversationRecord.currentVersion
    var id: UUID
    var createdAt: Date
    var updatedAt: Date
    /// The title the list shows: the beginning of the first message.
    var title: String
    var agent: StoredAgent
    /// The folders excluded from agents that applied: the conversation may hold text from folders that are not
    /// excluded now, and the other way round.
    var excludedFolders: [String]
    /// The session of an ACP agent that kept it (`session/load`), `nil` for the other agents.
    var acpSessionID: String?
    var entries: [Lossy<StoredEntry>]

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// The title of a conversation: the first line of the first message, cut.
    static func title(of text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > 80 ? String(trimmed.prefix(79)) + "…" : trimmed
    }
}

/// What the list of the history and the protection of notes need to know about a conversation, kept next to the
/// conversation in `<id>.meta` so that neither has to read the whole file. It names the notes the conversation holds
/// (the title and the names of the notes are of the same kind as the text of the conversation): when the conversation is
/// encrypted, the header shrinks to the date.
struct ConversationHeader: Codable, Equatable, Sendable {
    var version = ConversationRecord.currentVersion
    var id: UUID
    var updatedAt: Date
    /// `true` for the header of an encrypted conversation: nothing else is in it.
    var isLocked: Bool?
    var title: String?
    var agent: StoredAgent?
    /// The notes whose text entered the conversation (docs/16).
    var evidence: ConversationEvidence?
    /// What was protected when the conversation began, as `ProtectionDigest`s: only a note protected after it can have
    /// been read before (when the evidence is open ended or names a note that is gone). Shrinks with the protection.
    var started: [String]?

    static func plain(
        of record: ConversationRecord, evidence: ConversationEvidence, started: Set<String>
    ) -> ConversationHeader {
        ConversationHeader(
            id: record.id, updatedAt: record.updatedAt, title: record.title, agent: record.agent, evidence: evidence,
            started: started.sorted())
    }

    static func locked(id: UUID, updatedAt: Date) -> ConversationHeader {
        ConversationHeader(id: id, updatedAt: updatedAt, isLocked: true)
    }
}

/// Who the conversation talked to when it was saved.
struct StoredAgent: Codable, Equatable, Sendable {
    /// `api`, `device` or `acp`.
    var backend: String
    /// `ProviderChoice.rawValue` of the direct API.
    var provider: String?
    /// The ID of the ACP agent of the settings.
    var acpID: String?
    /// The name the list shows.
    var name: String
}

/// An element that decodes to `nil` when it is damaged or from a newer version, so one bad entry does not take the
/// whole conversation with it.
struct Lossy<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    var value: Value?

    init(_ value: Value?) { self.value = value }

    init(from decoder: any Decoder) throws {
        value = try? decoder.singleValueContainer().decode(Value.self)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        if let value { try container.encode(value) } else { try container.encodeNil() }
    }
}

// MARK: - Entries

/// An entry of the conversation as it is saved.
enum StoredEntry: Codable, Equatable, Sendable {
    case user(text: String, note: String?, selectionCharacters: Int?)
    case assistant(text: String)
    case tool(name: String, isFinished: Bool, isError: Bool, isInterrupted: Bool, step: AgentStep?, input: String?)
    case proposal(StoredProposal)
    case skipped(path: String)
    case notice(StoredNotice)
    case plan([StoredPlanItem])
    case toolCall(StoredToolCall)
    case externalChanges(paths: [String], rescan: Bool)
    /// What the message before it had attached: the name, type and size, never the content (docs/08, "Přílohy ve
    /// zprávě"). It follows its `user` entry and is restored onto it, not shown as an entry of its own.
    case userAttachments([AgentAttachmentInfo])
}

struct StoredPlanItem: Codable, Equatable, Sendable {
    var content: String
    var status: AgentPlanItem.Status
}

struct StoredToolCall: Codable, Equatable, Sendable {
    var id: String
    var kind: AgentToolCard.Kind
    var status: AgentToolCard.Status
    var step: AgentStep?
    var input: String?
    var detail: String?
    var paths: [String]
    /// Why the call failed (the category only) and the exit code of a command; absent in older records.
    var failure: AgentStepFailure?
    var exitCode: Int?
    /// What the agent said about the error (shortened, only when it could be shown) and whether it was left out; both
    /// absent in older records.
    var errorText: String?
    var errorWithheld: Bool?
    /// The agent sent a command; absent in older records.
    var sentCommand: Bool?

    init(
        id: String, kind: AgentToolCard.Kind, status: AgentToolCard.Status, step: AgentStep?, input: String?,
        detail: String?, paths: [String], failure: AgentStepFailure? = nil, exitCode: Int? = nil,
        errorText: String? = nil, errorWithheld: Bool? = nil, sentCommand: Bool? = nil
    ) {
        self.id = id
        self.kind = kind
        self.status = status
        self.step = step
        self.input = input
        self.detail = detail
        self.paths = paths
        self.failure = failure
        self.exitCode = exitCode
        self.errorText = errorText
        self.errorWithheld = errorWithheld
        self.sentCommand = sentCommand
    }
}

struct StoredProposal: Codable, Equatable, Sendable {
    var id: UUID
    /// `edit` or `create`.
    var kind: String
    var path: String
    var summary: String
    var baseText: String
    var proposedText: String
    /// `pending`, `applied`, `rejected` or `conflicted`.
    var status: String

    /// The texts of a larger proposal are not kept (the file would grow without a limit): the card then shows the summary.
    static let textLimit = 200_000
}

enum StoredNotice: Codable, Equatable, Sendable {
    case cancelled, outputLimit, refusal, foldersChanged, notesProtected, permissionChanged, noteNotSaved, turnLimit
    case switchedTo(String)
    case readOnlyHistory
    case freshAgentContext
}

// MARK: - Conversion

extension StoredEntry {
    /// The saved form of an entry; `nil` for what is not saved.
    init?(_ entry: AgentChatEntry) {
        switch entry.kind {
        case .user(let text, let note, let selection):
            self = .user(text: text, note: note, selectionCharacters: selection)
        case .assistant(let text):
            self = .assistant(text: text)
        case .tool(let name, let finished, let isError):
            let step = entry.step.map(Self.sanitized)
            self = .tool(
                name: name, isFinished: finished, isError: isError, isInterrupted: entry.isInterrupted, step: step,
                input: (step?.showsInput ?? false) ? entry.stepInput : nil)
        case .proposal(let proposal, _, _):
            self = .proposal(StoredProposal(proposal))
        case .skipped(let path):
            self = .skipped(path: path)
        case .notice(let notice):
            guard let stored = StoredNotice(notice) else { return nil }
            self = .notice(stored)
        case .plan(let items):
            self = .plan(items.map { StoredPlanItem(content: $0.content, status: $0.status) })
        case .toolCall(let card):
            let step = card.step.map(Self.sanitized)
            self = .toolCall(
                StoredToolCall(
                    id: card.id, kind: card.kind, status: card.status, step: step,
                    input: (step?.showsInput ?? false) ? card.input : nil,
                    detail: (step?.showsOutput ?? false) ? card.detail : nil,
                    paths: (step?.isProtected ?? false) ? [] : card.paths,
                    failure: card.status == .failed ? card.failure : nil, exitCode: card.exitCode,
                    // The text of the error is kept like the command: only of a call that is open.
                    errorText: card.status == .failed && (step?.showsInput ?? false) ? card.errorText : nil,
                    errorWithheld: card.status == .failed && card.isErrorRecorded ? card.errorWithheld : nil,
                    sentCommand: card.sentCommand))
        case .externalChanges(let paths, let rescan):
            self = .externalChanges(paths: paths, rescan: rescan)
        case .failure, .remoteConflicts, .agentNote:
            return nil
        }
    }

    /// The saved form of the transcript: every saved entry, and after a message that had attachments an entry with
    /// what they were.
    static func stored(_ entries: [AgentChatEntry]) -> [Lossy<StoredEntry>] {
        entries.flatMap { entry -> [Lossy<StoredEntry>] in
            guard let stored = StoredEntry(entry) else { return [] }
            guard case .user = entry.kind, !entry.attachments.isEmpty else { return [Lossy(stored)] }
            return [Lossy(stored), Lossy(.userAttachments(entry.attachments))]
        }
    }

    /// A step that touches what the agent may not see has no name and no detail.
    private static func sanitized(_ step: AgentStep) -> AgentStep {
        guard step.isProtected else { return step }
        var result = step
        result.showsInput = false
        result.showsOutput = false
        return result
    }
}

extension StoredProposal {
    init(_ proposal: EditProposal) {
        let fits = proposal.baseText.count <= Self.textLimit && proposal.proposedText.count <= Self.textLimit
        id = proposal.id
        kind = proposal.kind == .create ? "create" : "edit"
        path = proposal.path
        summary = proposal.summary
        baseText = fits ? proposal.baseText : ""
        proposedText = fits ? proposal.proposedText : ""
        switch proposal.status {
        case .pending: status = "pending"
        case .applied: status = "applied"
        case .rejected: status = "rejected"
        case .conflicted: status = "conflicted"
        }
    }

    /// The proposal as the panel shows a restored conversation: it belongs to no store any more, so one that was
    /// waiting counts as rejected.
    var proposal: EditProposal {
        let resolved: ProposalStatus =
            switch status {
            case "applied": .applied
            case "conflicted": .conflicted
            default: .rejected
            }
        return EditProposal(
            id: id, kind: kind == "create" ? .create : .edit, path: path, summary: summary, baseText: baseText,
            proposedText: proposedText, status: resolved)
    }
}

extension StoredNotice {
    init?(_ notice: AgentNotice) {
        switch notice {
        case .cancelled: self = .cancelled
        case .outputLimit: self = .outputLimit
        case .refusal: self = .refusal
        case .foldersChanged: self = .foldersChanged
        case .notesProtected: self = .notesProtected
        case .permissionChanged: self = .permissionChanged
        case .switchedTo(let name): self = .switchedTo(name)
        case .noteNotSaved: self = .noteNotSaved
        case .turnLimit: self = .turnLimit
        case .readOnlyHistory: self = .readOnlyHistory
        case .freshAgentContext: self = .freshAgentContext
        // Not saved: it would hang at the top of the new conversation when it is opened from the history.
        case .conversationDeleted, .onDeviceFallback, .recipientGone:
            return nil
        }
    }

    var notice: AgentNotice {
        switch self {
        case .cancelled: .cancelled
        case .outputLimit: .outputLimit
        case .refusal: .refusal
        case .foldersChanged: .foldersChanged
        case .notesProtected: .notesProtected
        case .permissionChanged: .permissionChanged
        case .noteNotSaved: .noteNotSaved
        case .turnLimit: .turnLimit
        case .switchedTo(let name): .switchedTo(name)
        case .readOnlyHistory: .readOnlyHistory
        case .freshAgentContext: .freshAgentContext
        }
    }
}

/// An entry of the panel made from a saved one.
struct RestoredEntry {
    var kind: AgentChatEntry.Kind
    var step: AgentStep?
    var input: String?
    var interrupted = false
    /// Set for the saved attachments of the message before: they belong to that entry, `kind` is a placeholder.
    var attachments: [AgentAttachmentInfo]?
}

extension AgentChatEntry.Kind {
    /// The entry of the panel for a saved one, with the calls that had not finished marked as interrupted.
    static func restored(_ stored: StoredEntry) -> RestoredEntry {
        switch stored {
        case .user(let text, let note, let selection):
            return RestoredEntry(kind: .user(text: text, note: note, selectionCharacters: selection))
        case .assistant(let text):
            return RestoredEntry(kind: .assistant(text: text))
        case .tool(let name, let finished, let isError, let interrupted, let step, let input):
            return RestoredEntry(
                kind: .tool(name: name, isFinished: finished, isError: isError), step: step, input: input,
                interrupted: interrupted || !finished)
        case .proposal(let proposal):
            return RestoredEntry(kind: .proposal(proposal.proposal, problem: nil, isBusy: false))
        case .skipped(let path):
            return RestoredEntry(kind: .skipped(path: path))
        case .notice(let notice):
            return RestoredEntry(kind: .notice(notice.notice))
        case .plan(let items):
            return RestoredEntry(kind: .plan(items.map { AgentPlanItem(content: $0.content, status: $0.status) }))
        case .toolCall(let call):
            var card = AgentToolCard(
                id: call.id, title: "", kind: call.kind, status: call.status, detail: call.detail, paths: call.paths)
            if card.status == .pending || card.status == .running { card.status = .interrupted }
            card.step = call.step
            card.input = call.input
            card.failure = call.failure
            card.exitCode = call.exitCode
            card.errorText = call.errorText
            card.sentCommand = call.sentCommand ?? false
            card.errorWithheld = call.errorWithheld ?? false
            card.isErrorRecorded = call.errorWithheld != nil || call.status != .failed
            return RestoredEntry(kind: .toolCall(card))
        case .externalChanges(let paths, let rescan):
            return RestoredEntry(kind: .externalChanges(paths: paths, rescan: rescan))
        case .userAttachments(let infos):
            return RestoredEntry(kind: .skipped(path: ""), attachments: infos)
        }
    }
}
