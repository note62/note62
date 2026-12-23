import EditorKit
import Foundation
import MarkdownKit
import SyncKit
import VaultKit

// "Restore This Version" of the note history (docs/09): the whole text of the note, frontmatter included, is replaced
// with an earlier version. What was there before first becomes a version of the history, so a restore loses nothing and
// is taken back the same way.

/// Why a version was not restored; nothing was replaced then.
public enum NoteRestoreFailure: LocalizedError, Equatable, Sendable {
    /// The note was locked, moved or deleted meanwhile.
    case unavailable
    /// The file is not what was read: somebody else changed it.
    case changed
    /// What is typed could not be saved, or a conflict with the file is not settled.
    case notSaved
    /// The present text could not be kept in the history.
    case historyNotStored
    /// The version cannot take the `id` of the note.
    case noteID
    /// The note cannot be written.
    case readOnly
    /// The editor has the version, but its save did not succeed; the editor goes on trying.
    case notStored
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable:
            String(localized: "The note was locked, moved or deleted. Nothing was replaced.")
        case .changed:
            String(localized: "The note changed meanwhile. Nothing was replaced.")
        case .notSaved:
            String(localized: "The note has changes that cannot be saved. Settle that first. Nothing was replaced.")
        case .historyNotStored:
            String(localized: "The present text could not be kept in the history. Nothing was replaced.")
        case .noteID:
            String(localized: "This version cannot keep the ID that links to the note use. Nothing was replaced.")
        case .readOnly:
            String(localized: "The note cannot be written. Nothing was replaced.")
        case .notStored:
            String(localized: "The version is in the editor, but it could not be saved yet.")
        case .failed(let message): message
        }
    }
}

enum NoteRestoreText {
    /// Whether the texts are the same to the byte. `==` also takes a letter and its decomposed form as equal, which
    /// a file does not.
    static func same(_ first: String, _ second: String) -> Bool { first.utf8.elementsEqual(second.utf8) }

    static func hasID(_ text: String) -> Bool {
        if case .valid = NoteIdentity.state(in: text) { true } else { false }
    }

    /// The text a restore of `version` gives the note at `path` whose text is `current`: the version with the stable
    /// `id` of the note, which links depend on (docs/02). `nil` when the version cannot take it.
    static func restored(_ version: String, over current: String, at path: String) -> String? {
        let text = NoteText.normalized(version, at: path)
        guard OpenNote.takesStableID(path), case .valid(let id) = NoteIdentity.state(in: current) else { return text }
        if NoteIdentity.state(in: text) == .valid(id) { return text }
        return NoteIdentity.settingID(id, in: text, replacing: true)
    }
}

extension VaultSession {
    /// Whether "Restore This Version" is offered for the note: it has a history and its file can be written.
    public func canRestoreNote(at path: String) -> Bool {
        guard offersHistory(for: path), let url = try? vault.url(for: path) else { return false }
        let files = FileManager.default
        return files.isWritableFile(atPath: url.path)
            && files.isWritableFile(atPath: url.deletingLastPathComponent().path)
    }

    /// Replaces the text of the note at `path` with `version` (the text of a version of its history). An open note
    /// changes in its editor, as one edit that Undo takes back; any other one is written atomically, keeping its BOM
    /// and line endings, only while the file is still what was read.
    /// - Throws: ``NoteRestoreFailure``; nothing is replaced then.
    public func restoreNote(at path: String, to version: String) async throws {
        try await restoreNote(at: path, to: version, beforeWriting: nil)
    }

    /// `beforeWriting` runs after the present text was kept and before the note is changed (tests use it to change
    /// things meanwhile).
    func restoreNote(at path: String, to version: String, beforeWriting: (@MainActor () async -> Void)?) async throws {
        try refuseRestore(of: path)
        guard canRestoreNote(at: path) else { throw NoteRestoreFailure.readOnly }
        // What is typed in any window of the vault is saved first: the file then says what the note is.
        let editors = Self.editors(ofVault: vault.id, at: path)
        for editor in editors { editor.flushNow() }
        guard editors.allSatisfy({ !$0.isDirty && $0.editor.conflict == nil }) else {
            throw NoteRestoreFailure.notSaved
        }
        unsavedClosedNotes.removeAll { !$0.isDirty }
        if let open = openEditor(of: path) {
            try await restore(version, through: open, beforeWriting: beforeWriting)
        } else {
            try await restoreFile(version, at: path, beforeWriting: beforeWriting)
        }
    }

    /// The editor that shows the note: the one of this window, else of another window of the vault.
    private func openEditor(of path: String) -> OpenNote? {
        editor(holding: path) ?? Self.editors(ofVault: vault.id, at: path).first
    }

    private func refuseRestore(of path: String) throws {
        let files = FileManager.default
        guard !isLockedPath(path), busyError(for: path) == nil, let url = try? vault.url(for: path),
            files.fileExists(atPath: url.path), !files.fileExists(atPath: url.path + Vault.lockedSuffix)
        else { throw NoteRestoreFailure.unavailable }
    }

    private func restore(
        _ version: String, through open: OpenNote, beforeWriting: (@MainActor () async -> Void)?
    ) async throws {
        let path = open.path
        var disk = try await readForRestore(path)
        // A change of the file that the editor has not heard of yet would be overwritten by its next save.
        guard
            NoteRestoreText.same(
                NoteText.normalized(disk, at: path), NoteText.normalized(open.editor.baseline, at: path))
        else { throw NoteRestoreFailure.changed }
        // The text is kept again while the user goes on typing: what is replaced is always in the history.
        for _ in 0..<3 {
            let present = open.editor.text
            // An ID that only the editor shows yet goes into a version without one, or the save adds it as a second edit.
            let own = NoteRestoreText.hasID(disk) || NoteRestoreText.hasID(version) ? disk : present
            guard let restored = NoteRestoreText.restored(version, over: own, at: path) else {
                throw NoteRestoreFailure.noteID
            }
            if NoteRestoreText.same(NoteText.normalized(present, at: path), restored) { return }
            try await keepInHistory(present, of: path)
            await beforeWriting?()
            // The file may have changed while the text was kept.
            let latest = try await readForRestore(path)
            guard NoteRestoreText.same(latest, disk) else {
                // A save of the editor itself is no change by somebody else: the next round starts from it.
                guard
                    NoteRestoreText.same(
                        NoteText.normalized(latest, at: path), NoteText.normalized(open.editor.baseline, at: path))
                else { throw NoteRestoreFailure.changed }
                disk = latest
                continue
            }
            try refuseRestore(of: path)
            guard !open.closed, open.editor.conflict == nil else { throw NoteRestoreFailure.changed }
            if NoteRestoreText.same(open.editor.text, present) {
                // A text view that is read-only for real keeps its text.
                guard open.editor.applyAppTextChange(to: restored),
                    NoteRestoreText.same(open.editor.text, restored)
                else { throw NoteRestoreFailure.readOnly }
                open.flushNow()
                guard !open.isDirty, open.editor.conflict == nil else { throw NoteRestoreFailure.notStored }
                return
            }
        }
        throw NoteRestoreFailure.changed
    }

    private func restoreFile(
        _ version: String, at path: String, beforeWriting: (@MainActor () async -> Void)?
    ) async throws {
        let current = try await readForRestore(path)
        guard let restored = NoteRestoreText.restored(version, over: current, at: path) else {
            throw NoteRestoreFailure.noteID
        }
        if NoteRestoreText.same(NoteText.normalized(current, at: path), restored) { return }
        try await keepInHistory(current, of: path)
        await beforeWriting?()
        try refuseRestore(of: path)
        // An editor that opened the note meanwhile takes the change itself.
        if let open = openEditor(of: path) {
            return try await restore(version, through: open, beforeWriting: nil)
        }
        let vault = vault
        do {
            try await OffMain.job {
                try vault.replaceNoteKeepingForm(restored, at: path, ifUnchangedFrom: current)
            }.value
        } catch VaultError.conflict {
            throw NoteRestoreFailure.changed
        } catch {
            throw NoteRestoreFailure.failed(NoteFailure(error).message)
        }
        await handle([.changed(path)])
    }

    private func readForRestore(_ path: String) async throws -> String {
        let vault = vault
        do {
            return try await OffMain.job { try vault.readNote(at: path) }.value
        } catch {
            throw NoteRestoreFailure.failed(NoteFailure(error).message)
        }
    }

    /// Keeps `text` as a version of `path`, as a saved one: a locking forgets those (docs/16). Read back, so that the
    /// note is replaced only when the version is there in full.
    private func keepInHistory(_ text: String, of path: String) async throws {
        guard let directory = versionHistoryDirectory else { throw NoteRestoreFailure.historyNotStored }
        // The note may have been locked while it was read, and its saved versions forgotten: no plain text goes back.
        try refuseRestore(of: path)
        let history = SharedVersionHistories.history(directory: directory, deviceName: SyncServices.deviceName())
        let data = Data(text.utf8)
        // Registered on the main actor right after the checks: a locking that starts now waits for it.
        let write = SaveVersionRecorder.tracked(history) { try await Self.keep(data, of: path, in: history) }
        do { try await write.value } catch { throw NoteRestoreFailure.historyNotStored }
    }

    private nonisolated static func keep(_ data: Data, of path: String, in history: StoredVersionHistory) async throws {
        let hash = ContentHash.sha256Hex(data)
        // An entry of the index whose content is missing is no version: it is dropped once and the text kept again.
        for _ in 0..<2 {
            try await history.preserve(path: path, data: data, reason: .saved)
            guard let version = try await history.versions(of: path).first(where: { $0.hash == hash }) else { break }
            if (try? await history.data(for: version)) == data { return }
            _ = try await history.forget(versionIDs: [version.id])
        }
        throw NoteRestoreFailure.historyNotStored
    }
}
