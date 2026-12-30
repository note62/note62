import Foundation
import LockKit
import Observation
import VaultKit

/// What the lock dialog is about (docs/16).
public enum LockFlow: Identifiable, Equatable, Sendable {
    case lock(path: String, isFolder: Bool)
    case unlockForGood(path: String, isFolder: Bool)
    case recoveryKey
    /// Unlocks all password protected notes of the vault (the lock in the ribbon, File menu).
    case unlockAll
    /// The way back with the recovery key (Settings): the unlock dialog with that part opened.
    case resetPassword

    public var id: String {
        switch self {
        case .lock(let path, _): "lock:" + path
        case .unlockForGood(let path, _): "unlock:" + path
        case .recoveryKey: "recovery"
        case .unlockAll: "unlockAll"
        case .resetPassword: "resetPassword"
        }
    }
}

/// The state and the work of the dialog for locking and unlocking for good, the first set-up of the password and the
/// recovery key. The apps only draw it.
@MainActor
@Observable
public final class LockFlowModel {
    public let flow: LockFlow
    public var password = ""
    public var repeated = ""
    public var withRecovery = true
    public private(set) var busy = false
    public private(set) var error: String?
    /// The 24 words, shown once.
    public private(set) var recovery: RecoveryKey?
    /// What went wrong in a folder, `nil` when all went well.
    public private(set) var summary: String?
    /// The lock was done and the dialog stays open only to tell about the Keychain.
    public private(set) var finished = false
    /// What protecting would do to the attachments of the notes (docs/16), read when the dialog opens.
    public private(set) var plan = AttachmentProtectionPlan()
    /// The readable notes of the folder being protected, `nil` for a note or before the plan is read.
    private(set) var folderNotes: Int?
    /// The plan is not read yet (a flow that locks starts so, and `loadPlan` ends it whatever comes of it): protecting
    /// waits for it, or a shared attachment would be copied with no word about it.
    public private(set) var isPlanning = false
    /// Runs while the plan is read (a test looks at the dialog meanwhile).
    @ObservationIgnored var whilePlanning: (@MainActor () async -> Void)?
    /// What happens to an attachment that other notes link to as well.
    public var sharedChoice = SharedAttachmentChoice.copy
    /// The number of saved conversations that cannot be encrypted: the dialog asks whether to delete them and protect
    /// the notes, or to leave everything as it is (`answerHistoryLoss`). `nil` when nothing is asked.
    public internal(set) var historyLoss: Int?
    @ObservationIgnored var historyLossAnswer: CheckedContinuation<HistoryLossChoice, Never>?

    /// The protected attachments no protected note links to, found after notes were unprotected (docs/16): the
    /// dialog offers to unprotect them as well (`releaseOrphans`). Empty when nothing is offered.
    public private(set) var orphans: [String] = []

    @ObservationIgnored let session: VaultSession
    private var locks: VaultLockModel { session.locks }

    public init(session: VaultSession, flow: LockFlow) {
        self.session = session
        self.flow = flow
        if case .lock = flow { isPlanning = true }
    }

    /// Reads what protecting would do to the attachments (only for locking).
    public func loadPlan() async {
        guard case .lock(let path, let isFolder) = flow else { return }
        isPlanning = true
        defer { isPlanning = false }
        await whilePlanning?()
        plan = await currentPlan(path, isFolder: isFolder)
        folderNotes = isFolder ? readableNotes(inFolder: path) : nil
    }

    /// The plan of the text as it is in the editor: unsaved changes are written first, so that a link typed a moment
    /// ago is in it.
    private func currentPlan(_ path: String, isFolder: Bool) async -> AttachmentProtectionPlan {
        session.saveOpenNote()
        return isFolder
            ? await session.attachmentPlan(forLockingFolder: path) : await session.attachmentPlan(forLocking: [path])
    }

    /// The vault has no keys yet and the flow locks a note: the dialog asks for the first password.
    public var needsSetUp: Bool {
        if case .lock = flow { return locks.state == .notConfigured }
        return false
    }

    public var isUnlockAll: Bool {
        switch flow {
        case .unlockAll, .resetPassword: true
        default: false
        }
    }

    public var startsWithRecovery: Bool {
        if case .resetPassword = flow { return true }
        return false
    }

    /// The dialog is over (the action ran, or it only tells what happened): the button says Done.
    public var isDone: Bool { summary != nil || finished || !orphans.isEmpty }

    /// The sentence that offers to unprotect `orphans`, `nil` when nothing is offered.
    public var orphanNotice: String? {
        orphans.isEmpty
            ? nil
            : String(
                localized:
                    "Protected attachments that no protected note links to: \(orphans.count). Remove their protection too?"
            )
    }

    public var canPerform: Bool {
        !busy && !isPlanning && !(needsSetUp && (password.isEmpty || password != repeated))
    }

    public var title: String {
        switch flow {
        case .lock(let path, let isFolder):
            if isFolder {
                return String(localized: "Protect the folder “\(VaultPath.name(of: path))” with a password?")
            }
            return String(localized: "Protect “\(LockedNoteName.stem(VaultPath.name(of: path)))” with a password?")
        case .unlockForGood(let path, let isFolder):
            if isFolder {
                return String(localized: "Remove the password protection of the folder “\(VaultPath.name(of: path))”?")
            }
            return String(
                localized: "Remove the password protection of “\(LockedNoteName.stem(VaultPath.name(of: path)))”?")
        case .recoveryKey: return String(localized: "Create a recovery key")
        case .unlockAll: return String(localized: "Unlock all password protected notes")
        case .resetPassword: return String(localized: "Reset the password with the recovery key")
        }
    }

    public var message: String {
        switch flow {
        case .lock(_, isFolder: true):
            String(
                localized: """
                    The notes and files of this folder are encrypted and the plain files are removed from the vault. \
                    Copies outside Note62 stay: backups, file versions of a server, the history of a synchronization. \
                    Delete those if they held sensitive text. A saved conversation with the agent that held the text \
                    of a note in this folder is encrypted too and opens only while the notes are unlocked. The records \
                    an agent program keeps on its own and what an API provider received are out of the reach of Note62.
                    """)
        case .lock:
            String(
                localized: """
                    The text is encrypted and the plain file is removed from the vault. Copies outside Note62 stay: \
                    backups, file versions of a server, the history of a synchronization. \
                    Delete those if they held sensitive text. A saved conversation with the agent that held the text \
                    of this note is encrypted too and opens only while the notes are unlocked. The records an agent \
                    program keeps on its own and what an API provider received are out of the reach of Note62.
                    """)
        case .unlockForGood(_, let isFolder):
            if isFolder {
                String(localized: "The notes and files are decrypted and stored as readable files again.")
            } else {
                String(localized: "The notes are decrypted and stored as plain Markdown files again.")
            }
        case .unlockAll, .resetPassword: ""
        case .recoveryKey:
            String(
                localized: """
                    A recovery key opens the locked notes when you forget the password. It replaces an earlier one. \
                    Keep it somewhere safe and offline.
                    """)
        }
    }

    /// What the first password of the vault is for, said above its fields.
    public var setUpMessage: String {
        String(
            localized: """
                The vault “\(session.vault.name)” has no password for protected notes yet. Each vault has its own, \
                and this one will protect the notes, folders and journals of this vault. It is not stored anywhere: \
                without it and without the recovery key, they are lost for good.
                """)
    }

    public var actionTitle: String {
        switch flow {
        case .lock: String(localized: "Protect")
        case .unlockForGood: String(localized: "Remove Protection")
        case .recoveryKey: String(localized: "Create")
        case .unlockAll, .resetPassword: String(localized: "Unlock")
        }
    }

    /// Does what the dialog asks for. Returns `true` when the dialog can close at once; `false` when it stays to show
    /// the recovery key, what went wrong in a folder, the Keychain notice or an error.
    public func perform() async -> Bool {
        busy = true
        defer { busy = false }
        error = nil
        do {
            switch flow {
            case .lock(let path, let isFolder):
                return try await lock(path, isFolder: isFolder)
            case .unlockForGood(let path, let isFolder):
                var result = FolderLockResult()
                if isFolder {
                    result = try await session.unlockFolderPermanently(path)
                } else {
                    result.attachments = try await session.unlockNotePermanently(path)
                }
                summary = Self.summary(result)
                // An attachment that stayed encrypted because a note of the batch could not be read.
                orphans = await session.orphanedProtectedAttachments()
                return summary == nil && orphans.isEmpty
            case .recoveryKey:
                recovery = try locks.addRecoveryKey()
                return false
            case .unlockAll, .resetPassword:
                return false
            }
        } catch NoteLockFailure.cancelled {
            // The person chose to leave everything as it is.
            return true
        } catch {
            self.error = LockText.message(error)
            return false
        }
    }

    /// Unprotects the attachments of `orphans`. Links are read again first: what a protected note links to now stays
    /// encrypted.
    public func releaseOrphans() async {
        busy = true
        defer { busy = false }
        error = nil
        do {
            var result = FolderLockResult()
            result.attachments = try await session.releaseOrphanedAttachments()
            orphans = []
            // What the first step reported (notes that failed) stays; the flow is done either way.
            summary = [summary, Self.summary(result)].compactMap { $0 }.joined(separator: "\n").nilIfEmpty
            finished = true
        } catch {
            self.error = LockText.message(error)
        }
    }

    private func lock(_ path: String, isFolder: Bool) async throws -> Bool {
        // The notes changed since the dialog showed the plan: a shared attachment it did not name is not handled by a
        // choice nobody saw. The dialog shows the new plan and protects at the next request.
        let fresh = await currentPlan(path, isFolder: isFolder)
        if fresh.shared != plan.shared {
            plan = fresh
            error = String(localized: "The attachments of the notes changed. Check the choice and protect again.")
            return false
        }
        var created: RecoveryKey?
        let wasSetUp = needsSetUp
        if wasSetUp {
            created = try await locks.setUp(password: password, withRecovery: withRecovery)
            password = ""
            repeated = ""
            // Shown whatever happens next: the keys exist now, and the words are never shown again.
            recovery = created
        }
        var result = FolderLockResult()
        let removePrompt = installHistoryLossPrompt()
        defer { removePrompt() }
        do {
            if isFolder {
                result = try await session.lockFolder(path, sharedAttachments: sharedChoice)
            } else {
                result.attachments = try await session.lockNote(path, sharedAttachments: sharedChoice)
            }
        } catch NoteLockFailure.cancelled {
            // The person left everything as it is; what the set-up created is still told (the recovery key, the Keychain).
            if created != nil { return false }
            if locks.deviceKeyStoreFailed && wasSetUp {
                finished = true
                return false
            }
            throw NoteLockFailure.cancelled
        }
        summary = Self.summary(result)
        guard created == nil, summary == nil else { return false }
        // After the set-up the dialog tells that the biometry is not available, instead of closing silently.
        if locks.deviceKeyStoreFailed && wasSetUp {
            finished = true
            return false
        }
        return true
    }

    private static func summary(_ result: FolderLockResult) -> String? {
        var lines: [String] = []
        if !result.failures.isEmpty {
            let first = LockText.message(result.failures[0].reason)
            lines.append(String(localized: "\(result.failures.count) notes could not be processed. First: \(first)"))
        }
        if let issue = result.attachments.issues.first {
            let count = result.attachments.issues.count
            let first = VaultPath.name(of: issue.path)
            lines.append(
                String(
                    localized: "Attachments that could not be processed stay as they were (\(count)). First: \(first)"))
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

extension String {
    fileprivate var nilIfEmpty: String? { isEmpty ? nil : self }
}
