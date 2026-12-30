import Observation
import VaultKit

/// The settings sheet of a journal, and of a new one (ADR 0015).
@MainActor
@Observable
public final class JournalSettingsModel: Identifiable {
    /// What the view does after ``submit()``.
    public enum Outcome {
        /// The journal was made. With `protect` the view goes on with the protection of the folder and its dialog.
        case created(path: String, protect: Bool)
        case saved(path: String)
        /// The settings are written; the rename has something to show (links that change, or why it failed), like any
        /// rename of a folder.
        case rename(RefactorModel)
    }

    /// The folder of the journal; `nil` for a new one.
    public let path: String?
    public var name: String
    /// Seconds after leaving it, one of ``JournalSettings/lockChoices``.
    public var lockAfter: Int
    public var suggestions: Bool
    public var recordPlace: Bool
    /// Agents may read the journal; only without protection.
    public var agents: Bool
    /// Shortcuts may offer the journal by name, on this device only; matters while it is protected (docs/10).
    public var shortcuts = false
    /// A new journal is to be protected. The protection of an existing one is the one of its folder
    /// (``Journal/isProtected``) and is turned on and off there, not by this sheet.
    public var protects = false
    public private(set) var isWorking = false
    public private(set) var error: JournalError?

    @ObservationIgnored private weak var session: VaultSession?

    /// A new journal.
    public init(session: VaultSession) {
        self.session = session
        path = nil
        name = ""
        let settings = JournalSettings(path: "")
        lockAfter = settings.lockAfter
        suggestions = settings.suggestions
        recordPlace = settings.recordPlace
        agents = settings.agents
    }

    /// The settings of an existing journal, as ``VaultSession/journalSettings(of:)`` read them.
    public init(session: VaultSession, settings: JournalSettings) {
        self.session = session
        path = settings.path
        name = VaultPath.name(of: settings.path)
        lockAfter = settings.lockAfter
        suggestions = settings.suggestions
        recordPlace = settings.recordPlace
        agents = settings.agents
        shortcuts = session.offersInShortcuts(settings.path)
    }

    public var canSubmit: Bool { !isWorking && !name.allSatisfy(\.isWhitespace) }

    /// Whether the journal is protected now or, a new one, is to be.
    public func isProtected(in session: VaultSession) -> Bool {
        path.map(session.isInLockedFolder) ?? (protects || isProtectedByFolder(in: session))
    }

    /// Whether a new journal is protected as part of the folder it is created in: there is nothing to choose then.
    public func isProtectedByFolder(in session: VaultSession) -> Bool {
        path == nil && session.isInLockedFolder(session.newJournalsFolder)
    }

    /// What the form says is wrong: why it failed, or why a new journal cannot be created at all.
    public func problem(in session: VaultSession) -> JournalError? {
        error ?? (path == nil ? session.newJournalsProblem : nil)
    }

    /// The protection of an existing journal can be removed only while the notes are unlocked.
    public func cannotUnprotect(in session: VaultSession) -> Bool {
        path != nil && isProtected(in: session) && session.locks.state != .unlocked
    }

    /// The switch of the protection. Of an existing journal it changes nothing here, it returns the dialog that does.
    public func setProtection(_ isOn: Bool) -> LockFlow? {
        guard let path else {
            protects = isOn
            return nil
        }
        return isOn ? .lock(path: path, isFolder: true) : .unlockForGood(path: path, isFolder: true)
    }

    /// Makes the journal, or writes its settings and renames it when the name changed. `nil`: it failed, see
    /// ``error``.
    public func submit() async -> Outcome? {
        guard canSubmit, let session else { return nil }
        isWorking = true
        defer { isWorking = false }
        error = nil
        do {
            guard let path else {
                let made = try await session.createJournal(named: name, settings: settings(at: ""))
                return .created(path: made, protect: protects && !session.isInLockedFolder(made))
            }
            try await session.saveJournalSettings(settings(at: path))
            session.setOffersInShortcuts(shortcuts, path)
            return await rename(path, in: session)
        } catch {
            self.error = JournalError(error)
            return nil
        }
    }

    private func settings(at path: String) -> JournalSettings {
        JournalSettings(
            path: path, lockAfter: lockAfter, suggestions: suggestions, recordPlace: recordPlace,
            agents: agents && !protects)
    }

    /// The rename of the folder with its checks and links; the mark goes with it.
    private func rename(_ path: String, in session: VaultSession) async -> Outcome {
        guard name != VaultPath.name(of: path), let model = session.renameModel(for: path) else {
            return .saved(path: path)
        }
        model.name = name
        guard model.canSubmit else { return .saved(path: path) }
        await model.submit()
        if case .done(let outcome) = model.phase { return .saved(path: outcome.destination) }
        return .rename(model)
    }
}
