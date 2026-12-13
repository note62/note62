import Foundation
import LockKit

/// Where the saved conversations of a vault live and how the history gets at the lock of the vault (docs/08, docs/16).
public struct AgentHistoryConfiguration {
    /// The folder of the history, outside the vault (`AgentHistoryStore.directory(vault:applicationSupport:)`).
    public var directory: URL
    /// The public key that encrypts a conversation: needs no unlock. `nil` when the vault has no lock keys.
    var publicKey: @MainActor () -> LockPublicKey?
    /// The session that opens an encrypted conversation, only while the notes are unlocked.
    var unlockedSession: @MainActor () -> LockSession?
    /// The state of the lock; reading it in an observed place makes the panel follow a lock of all notes.
    var lockState: @MainActor () -> VaultLockState
    /// Runs the handler before notes are encrypted (it gets their paths and the step to take; it returns how many
    /// conversations it could not encrypt and left); returns what removes it.
    var observeProtection: @MainActor (@escaping @MainActor ([String], HistoryProtectionStep) -> Int) -> () -> Void
    /// Runs the handler when notes were moved in the app; returns what removes it.
    var observeMoves: @MainActor (@escaping @MainActor ([(from: String, to: String)]) -> Void) -> () -> Void
    var now: @Sendable () -> Date

    /// The history of the window of `session`, in `directory`.
    @MainActor
    public init(session: VaultSession, directory: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        publicKey = { [weak session] in
            guard let locks = session?.locks else { return nil }
            locks.refresh()
            return try? locks.publicKey()
        }
        unlockedSession = { [weak session] in session?.locks.currentSession }
        lockState = { [weak session] in session?.locks.state ?? .locked }
        observeProtection = { [weak session] handler in session?.observeGuardedProtection(handler) ?? {} }
        observeMoves = { [weak session] handler in session?.observeMoves(handler) ?? {} }
        self.now = now
    }
}

/// A conversation of the history as the list shows it.
public struct AgentHistoryItem: Identifiable, Equatable, Sendable {
    public enum Content: Equatable, Sendable {
        /// A conversation that can be read: the title is the beginning of its first message.
        case conversation(title: String, agent: String)
        /// A conversation that held the text of a note protected later: it has no title and opens only while the notes
        /// are unlocked (docs/16).
        case locked
    }

    public let id: UUID
    public let date: Date
    public let content: Content
}

/// The result of opening a conversation of the history.
public enum AgentHistoryOpenResult: Equatable, Sendable {
    case opened
    /// The conversation is encrypted and the notes are locked.
    case needsUnlock
    /// The file is gone or damaged.
    case unavailable
}

/// What the panel keeps about the conversation that is saved.
@MainActor
final class ConversationState {
    let id: UUID
    let createdAt: Date
    /// When the conversation last changed (not when it was opened or saved).
    var updatedAt: Date
    var evidence: ConversationEvidence
    /// The `ProtectionDigest`s of what was protected when the conversation began (or was opened), and still is: see
    /// `ConversationEvidence.isAffected`.
    var started: Set<String>
    /// The session of the ACP agent of the conversation.
    var acpSessionID: String?
    /// The session to try to load with the first message (`session/load`).
    var acpResume: String?
    /// The conversation is encrypted: it is saved only encrypted.
    var isSealed: Bool
    /// It changed since it was handed to the disk.
    var isDirty = true
    /// Writes that failed one after the other (a full disk): the time to the next try grows with it.
    var failedWrites = 0

    init(
        id: UUID = UUID(), createdAt: Date, updatedAt: Date? = nil,
        evidence: ConversationEvidence = ConversationEvidence(), started: Set<String>, acpSessionID: String? = nil,
        isSealed: Bool = false
    ) {
        self.id = id
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.evidence = evidence
        self.started = started
        self.acpSessionID = acpSessionID
        self.isSealed = isSealed
        // A conversation that was opened is as it is on the disk until it changes.
        isDirty = updatedAt == nil
    }
}

/// The ids of the conversation that is open and the one that is shown, safe to read from any queue.
final class ShownConversationIDs: @unchecked Sendable {
    private let lock = NSLock()
    private var open: UUID?
    private var viewed: UUID?
    private var retention = 0

    /// Counts the conversations that were on screen: another number means another transcript (see `AgentPanelModel`).
    private(set) var epoch = 0
    func update(open id: UUID?) {
        lock.withLock {
            open = id
            epoch += 1
        }
    }
    func update(viewed id: UUID?) { lock.withLock { viewed = id } }
    /// The days the history is kept, as the settings say at the moment (read when the purge runs, not when it was queued).
    var retentionDays: Int {
        get { lock.withLock { retention } }
        set { lock.withLock { retention = newValue } }
    }
    var all: Set<UUID> { lock.withLock { Set([open, viewed].compactMap { $0 }) } }
}
