import Foundation
import VaultKit

// What the agent changed with its own tools, outside ACP (docs/08, "Zápis mimo Note62"). The files of the vault are
// remembered when a turn starts and compared when it ends, so every change can be shown as a diff and undone. What
// the agent writes is untrusted: nothing here follows a link, reads outside the vault or touches a path the agent
// may not see (`AgentNoteAccess`). A note that is locked (or was locked or unlocked meanwhile) is never reported: its
// readable text must not reach the panel.

/// Why a change comes without a diff.
public enum ACPChangeReason: Sendable, Equatable {
    /// The note is above the size that is kept.
    case tooLarge
    /// The note is not UTF-8 text.
    case notText
    /// The memory limit of the tracker was reached.
    case limit
    /// The vault could not be read completely before the turn, so it is not known whether the note is new.
    case incompleteSnapshot
    /// The person saved the note from the editor during the turn as well: the agent's part cannot be told apart.
    case editedByYou
}

/// Why `ACPClient.revert(path:)` did nothing.
public enum ACPRevertError: Error, Equatable, Sendable {
    /// The path is not one of the notes the last turn changed, or its earlier text was not kept, or the agent may not
    /// see it, or a newer turn replaced the list.
    case notAvailable
    /// The note is not what the diff showed any more (the person edited it, the agent went on).
    case conflict
    case failed
}

/// A note the agent changed with its own tools during a turn.
public struct ACPFileChange: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case created
        case modified
        /// The note is gone.
        case deleted
        /// The note differs, but its earlier text was not kept: there is no diff and nothing to undo (see `reason`).
        case changed
    }

    public var id: String { path }
    /// The vault-relative path.
    public let path: String
    public let kind: Kind
    /// The text before the turn (normalized); `nil` for a created note and for `changed`.
    public let before: String?
    /// The text after the turn (normalized); `nil` for a deleted note and for `changed`.
    public let after: String?
    /// For `changed`: why there is no diff.
    public let reason: ACPChangeReason?
    /// The bytes of the note before the turn (the BOM and the line endings as they were), for the undo.
    let original: Data?

    init(
        path: String, kind: Kind, before: String? = nil, after: String? = nil, reason: ACPChangeReason? = nil,
        original: Data? = nil
    ) {
        self.path = path
        self.kind = kind
        self.before = before
        self.after = after
        self.reason = reason
        self.original = original
        // Worked out here, where the comparison runs (off the main actor): the panel only shows it.
        diff = LineDiff.compute(old: before ?? "", new: after ?? "")
    }

    /// What the turn did, line by line.
    public let diff: [DiffLine]

    /// Whether `ACPClient.revert(path:)` can put the note back.
    public var isRevertible: Bool { kind != .changed }
}

/// The limits of the memory of the tracker. The notes beyond them are still compared (by size, time and a digest), only
/// their text is not kept.
struct ACPChangeLimits: Sendable {
    /// A note above this many bytes is not kept.
    var maxNoteBytes = 1_048_576
    /// The texts kept in all.
    var maxTotalBytes = 48 * 1_048_576
    /// The notes looked at; a vault with more is not tracked completely.
    var maxNotes = 20_000
}

/// The notes of the vault as they were when a turn started.
struct ACPBaseline: Sendable {
    struct Entry: Sendable {
        /// The text as it is in the file (the BOM is not in it), `nil` when it was not kept.
        var text: String?
        var hasBOM = false
        var size: Int
        /// The digest of the normalized text (`Hasher` is seeded per process: nobody can make a different text with
        /// the same one).
        var digest: Int
        var modified: Date?
        var reason: ACPChangeReason?

        var normalized: String? { text.map(NoteText.normalized) }

        var bytes: Data? {
            text.map { Data((hasBOM ? "\u{FEFF}" : "").utf8) + Data($0.utf8) }
        }
    }

    var entries: [String: Entry] = [:]
    /// The notes that were locked (a `.n62lock` twin) when the turn started: when the plain note appears, it was
    /// unlocked, not created.
    var lockedBefore: Set<String> = []
    /// Every note of the vault is in `entries`: a note that is not there was created. Not so when the scan failed or
    /// hit a limit.
    var isComplete = true

    static func digest(of text: String) -> Int {
        var hasher = Hasher()
        hasher.combine(NoteText.normalized(text))
        return hasher.finalize()
    }

    /// Reads the notes the agent may see. Symbolic links, locked notes, ignored paths, `.note62/` and the folders
    /// excluded from agents are not in the tree or are refused by `AgentNoteAccess`.
    static func capture(
        access: AgentNoteAccess, limits: ACPChangeLimits, unreadable: Set<String> = []
    ) -> ACPBaseline {
        var baseline = ACPBaseline()
        guard let tree = try? access.vault.scan() else {
            baseline.isComplete = false
            return baseline
        }
        if tree.issues.contains(where: { $0.kind == .unreadable }) { baseline.isComplete = false }
        for file in tree.files where file.path.lowercased().hasSuffix(".md" + Vault.lockedSuffix.lowercased()) {
            baseline.lockedBefore.insert(String(file.path.dropLast(Vault.lockedSuffix.count)))
        }
        var kept = 0
        for node in tree.notes where access.canUse(node.path) {
            // A note that cannot be opened is there, but its text is not known: when it can be read later, it must not
            // look created.
            if unreadable.contains(node.path) || access.isUnreadable(node.path) {
                baseline.isComplete = false
                continue
            }
            guard access.isPlainNote(node.path) else {
                // Locked in place or next to a twin: when it is unlocked during the turn, that is not a creation. A note
                // that is not there any more is not known either. No note is left out without a trace.
                if access.isPresent(node.path) {
                    baseline.lockedBefore.insert(node.path)
                } else {
                    baseline.isComplete = false
                }
                continue
            }
            if baseline.entries.count >= limits.maxNotes {
                baseline.isComplete = false
                break
            }
            guard let entry = entry(of: node, access: access, limits: limits, kept: &kept) else {
                baseline.isComplete = false
                continue
            }
            baseline.entries[node.path] = entry
        }
        return baseline
    }

    static func entry(
        of node: VaultNode, access: AgentNoteAccess, limits: ACPChangeLimits, kept: inout Int
    ) -> Entry? {
        do {
            let read = try access.vault.readNoteKeepingBOM(at: node.path, maxBytes: limits.maxNoteBytes)
            let size = read.text.utf8.count
            let digest = digest(of: read.text)
            if kept + size > limits.maxTotalBytes {
                return Entry(text: nil, size: size, digest: digest, modified: node.modified, reason: .limit)
            }
            kept += size
            return Entry(
                text: read.text, hasBOM: read.hasBOM, size: size, digest: digest, modified: node.modified)
        } catch VaultError.fileTooLarge {
            // Compared by size and time alone.
            return Entry(text: nil, size: Int(node.size), digest: 0, modified: node.modified, reason: .tooLarge)
        } catch VaultError.notUTF8 {
            return Entry(text: nil, size: Int(node.size), digest: 0, modified: node.modified, reason: .notText)
        } catch {
            return nil
        }
    }

    /// The differences between this baseline and the vault now, or `nil` when the vault cannot be read. Not in it:
    /// what the user approved as a proposal (`isOwn`), what the person saved from the editor (`userEdited`) and every
    /// note that is locked now, was locked or was unlocked meanwhile.
    func changes(
        access: AgentNoteAccess, limits: ACPChangeLimits, userEdited: Set<String>, unreadable extra: [String] = [],
        unreadableNotes: Set<String> = [], isOwn: (String, String) -> Bool
    ) -> [ACPFileChange]? {
        guard let tree = try? access.vault.scan() else { return nil }
        var result: [ACPFileChange] = []
        var seen = Set<String>()
        var kept = 0
        for node in tree.notes where access.canUse(node.path) {
            seen.insert(node.path)
            // A note that is there but cannot be opened is not a locked one: what it says now is not known, so the
            // comparison is incomplete for it (the person is told, nothing is offered for undo).
            if unreadableNotes.contains(node.path) || access.isUnreadable(node.path) {
                result.append(ACPFileChange(path: node.path, kind: .changed, reason: .incompleteSnapshot))
                continue
            }
            // A note that is locked now (in place or as a twin) is not told about, whatever it was before.
            guard access.isPlainNote(node.path) else { continue }
            let known = entries[node.path]
            // Unlocked meanwhile: not created.
            if known == nil, lockedBefore.contains(node.path) { continue }
            guard let current = Self.entry(of: node, access: access, limits: limits, kept: &kept) else {
                // Read failed half way (or the file went away): the text now is not known, new note or old.
                result.append(ACPFileChange(path: node.path, kind: .changed, reason: .incompleteSnapshot))
                continue
            }
            if let change = compare(node.path, known: known, current: current, isOwn: isOwn) {
                // Saved from the editor as well: told, but not offered for undo (the agent's part is not known).
                result.append(
                    userEdited.contains(node.path)
                        ? ACPFileChange(path: node.path, kind: .changed, reason: .editedByYou) : change)
            }
        }
        let unreadable = tree.issues.filter { $0.kind == .unreadable }.map(\.path) + extra
        for (path, known) in entries where !seen.contains(path) && access.canUse(path) {
            // Below a folder that could not be read now, a missing note is not a deleted one: it is not known.
            if unreadable.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
                result.append(ACPFileChange(path: path, kind: .changed, reason: .incompleteSnapshot))
                continue
            }
            // Locked meanwhile: its readable text must not be shown.
            if access.isPresent(path + Vault.lockedSuffix) { continue }
            if let before = known.normalized {
                result.append(ACPFileChange(path: path, kind: .deleted, before: before, original: known.bytes))
            } else {
                result.append(ACPFileChange(path: path, kind: .changed, reason: known.reason))
            }
        }
        return result.sorted { $0.path < $1.path }
    }

    private func compare(
        _ path: String, known: Entry?, current: Entry, isOwn: (String, String) -> Bool
    ) -> ACPFileChange? {
        guard let known else {
            guard isComplete else { return ACPFileChange(path: path, kind: .changed, reason: .incompleteSnapshot) }
            guard let after = current.normalized else {
                return ACPFileChange(path: path, kind: .changed, reason: current.reason)
            }
            return isOwn(path, after) ? nil : ACPFileChange(path: path, kind: .created, after: after)
        }
        if let before = known.normalized, let after = current.normalized {
            if before == after { return nil }
            if isOwn(path, after) { return nil }
            return ACPFileChange(path: path, kind: .modified, before: before, after: after, original: known.bytes)
        }
        if known.size == current.size, known.digest == current.digest, known.modified == current.modified { return nil }
        return ACPFileChange(path: path, kind: .changed, reason: known.reason ?? current.reason)
    }
}

extension ACPClient {
    /// Remembers the notes before the turn. Runs away from the actor: it reads files.
    func captureBaseline() async {
        let access = access
        let limits = changeLimits
        settled = [:]
        userEdited = []
        editorTexts = [:]
        for id in sessions.keys { sessions[id]?.modeRestores = 0 }
        // A remote agent writes into the copy of the vault on its server: what this device has is only what the
        // synchronization brings, which the panel follows with its own window (`RemoteChangeTracker`). Comparing the
        // local tree would take the pulls of others for the agent's work, and offer to undo them.
        guard !configuration.isRemote else {
            baseline = nil
            return
        }
        capturing = true
        turnEpoch += 1
        // A comparison of an earlier turn that outlived its wait is no longer this turn's: its result is dropped
        // (`finishSettling`) and the new turn settles its own baseline instead of waiting for it.
        settling = nil
        let unreadable = unreadableNotes
        // The snapshot reads the whole vault and cannot be interrupted: a cancelled turn does not wait for it.
        let captured = await valueUnlessCancelled {
            ACPBaseline.capture(access: access, limits: limits, unreadable: unreadable)
        }
        capturing = false
        baseline = captured
    }

    /// Compares the vault with the baseline and tells what the agent changed with its own tools. A note the user
    /// approved as a proposal of this client, or saved from the editor, is not one of them.
    /// - Parameter maxWait: the longest this waits for the comparison; a slower one goes on and announces its result
    ///   by itself, unless a newer turn began meanwhile.
    func settleChanges(maxWait: Duration? = nil) async {
        // A second caller (the end of the connection while the turn is settling) waits for the running comparison.
        if let running = settling {
            await Self.wait(for: running, upTo: maxWait)
            return
        }
        guard let baseline else { return }
        self.baseline = nil
        let access = access
        let limits = changeLimits
        let applied = appliedTexts
        let edited = userEdited
        let unreadable = unreadableFolders
        let unreadableNow = unreadableNotesAtEnd
        let epoch = turnEpoch
        let task = Task {
            let changes = await Task.detached {
                baseline.changes(
                    access: access, limits: limits, userEdited: edited, unreadable: unreadable,
                    unreadableNotes: unreadableNow, isOwn: { applied[$0] == $1 })
            }.value
            self.finishSettling(changes, epoch: epoch)
        }
        settling = task
        await Self.wait(for: task, upTo: maxWait)
    }

    /// Waits for the comparison that is running, however long it takes.
    func waitForSettling() async {
        await settling?.value
    }

    private func finishSettling(_ changes: [ACPFileChange]?, epoch: Int) {
        // The comparison of an earlier turn that ended after a new one began: the new turn owns the list now.
        guard epoch == turnEpoch else { return }
        settling = nil
        announce(changes)
    }

    /// Waits for the task, or for `limit` to pass (the task is not cancelled).
    private static func wait(for task: Task<Void, Never>, upTo limit: Duration?) async {
        guard let limit else {
            await task.value
            return
        }
        let finished = OneShot<Void>()
        let watcher = Task {
            await task.value
            finished.resolve(())
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            finished.resolve(())
        }
        await finished.wait()
        watcher.cancel()
        timer.cancel()
    }

    func announce(_ changes: [ACPFileChange]?) {
        guard let changes else {
            eventSink.yield(.changesUnknown)
            return
        }
        // The person may have saved a note while the comparison ran: that is told without a way back, not undone.
        let reconciled = changes.map { change in
            userEdited.contains(change.path) && change.isRevertible
                ? ACPFileChange(path: change.path, kind: .changed, reason: .editedByYou) : change
        }
        guard !reconciled.isEmpty else { return }
        for change in reconciled { settled[change.path] = change }
        eventSink.yield(.changesSettled(reconciled))
    }

    /// Notes the person saved from the editor during the turn (the vault remembers its own writes for a short time):
    /// the agent did not write them.
    func trackUserEdits(_ changes: [VaultChange]) {
        // Also while the comparison runs: a save then must not become a change that can be undone.
        guard baseline != nil || capturing || settling != nil else { return }
        // The watcher may report a rescan or a whole subtree instead of the files: the saves of the person are then
        // found among the notes the app wrote a short while ago.
        var paths: [String] = []
        for change in changes {
            switch change {
            case .changed(let path): paths.append(path)
            case .rescan: paths += access.vault.ownWrites.recentPaths
            case .subtreeChanged(let folder):
                paths += access.vault.ownWrites.recentPaths.filter { VaultPath.isDescendant($0, of: folder) }
            }
        }
        for path in paths {
            guard access.canUse(path),
                let current = try? access.vault.readNote(at: path, maxBytes: configuration.maxReadBytes)
            else {
                // Not readable now: nothing says the save was not the person's, so a recorded one stays.
                continue
            }
            let text = NoteText.normalized(current)
            // The text that an approved proposal left in the note is the agent's; any other own write is a save of the
            // person (the approved text may be stale: it is only forgotten when the watcher reports the change).
            if access.vault.ownWrites.contains(text, at: path), appliedText(for: path) != text {
                userEdited.insert(path)
                editorTexts[path] = text
            } else if userEdited.contains(path), editorTexts[path] == text {
                // The cache of own writes forgets after a while; the text of the save is kept for the turn, so an event
                // that changes nothing (a time stamp) does not turn the save into a write of the agent.
                continue
            } else {
                userEdited.remove(path)
                editorTexts[path] = nil
            }
        }
    }

    /// Puts a note the agent changed back as it was before the turn: the earlier bytes of a modified or deleted note,
    /// and the trash for a created one. Only while the note still is what the diff showed (`conflict` otherwise). What
    /// is in the note now goes to the trash of the vault first, so the undo can itself be undone and nothing the person
    /// typed meanwhile is lost. Nothing outside the vault, no hidden path (`.note62/`, locked notes, excluded
    /// folders) and no link is touched.
    public func revert(path: String) throws {
        guard let change = settled[path], change.isRevertible, access.canUse(path) else {
            throw ACPRevertError.notAvailable
        }
        let vault = access.vault
        do {
            switch change.kind {
            case .deleted:
                guard !access.isPresent(path), !access.isPresent(path + Vault.lockedSuffix),
                    let original = change.original
                else { throw VaultError.conflict(path) }
                try vault.createFile(original, at: path)
            case .modified, .created:
                guard access.isPlainNote(path), let after = change.after else { throw VaultError.conflict(path) }
                // Checked while the note is moved: a save that comes in between is put back, not trashed.
                try vault.moveToTrash(path, ifUnchangedFrom: after)
                if change.kind == .modified, let original = change.original {
                    do { try vault.createFile(original, at: path) } catch {
                        // Put back what was there; the trash holds the original bytes of it.
                        try? vault.createFile(Data(after.utf8), at: path)
                        throw error
                    }
                }
            case .changed:
                throw ACPRevertError.notAvailable
            }
        } catch VaultError.conflict, VaultError.alreadyExists, VaultError.notFound {
            throw ACPRevertError.conflict
        } catch let error as ACPRevertError {
            throw error
        } catch {
            throw ACPRevertError.failed
        }
        settled[path] = nil
        // What was put back is not a write of the agent.
        appliedTexts[path] = nil
    }

    /// What the last turn changed and has not been undone.
    public var settledChanges: [ACPFileChange] { settled.values.sorted { $0.path < $1.path } }

    /// Test hook: notes the next snapshot cannot open.
    func setUnreadableNotes(_ paths: Set<String>) { unreadableNotes = paths }

    /// Test hook: notes the next comparison cannot open (a permission cannot be relied on in a test).
    func setUnreadableNotesAtEnd(_ paths: Set<String>) { unreadableNotesAtEnd = paths }

    /// Test hook: what runs after the snapshot of the next turn.
    func setAfterCaptureHook(_ hook: (@Sendable () async -> Void)?) { afterCaptureHook = hook }

    /// Test hook: folders the next comparison treats as unreadable (a permission cannot be relied on in a test).
    func setUnreadableFolders(_ folders: [String]) { unreadableFolders = folders }

    /// Test hook: smaller limits of the tracker.
    func setChangeLimits(maxNotes: Int? = nil, maxNoteBytes: Int? = nil) {
        if let maxNotes { changeLimits.maxNotes = maxNotes }
        if let maxNoteBytes { changeLimits.maxNoteBytes = maxNoteBytes }
    }
}

/// The result of `work`, which runs off the calling task, or `nil` when the calling task is cancelled before it ends.
/// The work is not interrupted; its result is dropped.
func valueUnlessCancelled<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T? {
    let gate = OneShot<T?>()
    return await withTaskCancellationHandler {
        Task.detached { gate.resolve(work()) }
        return await gate.wait()
    } onCancel: {
        gate.resolve(nil)
    }
}
