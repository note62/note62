import EditorKit
import Foundation
import IndexKit
import LockKit
import VaultKit

// The notes Shortcuts and Siri know by name (docs/10, "App Intents"). What is offered here leaves the app for the
// system, so the rules are those of Spotlight (`SpotlightPlanner.isIndexable`) and they are asked again when an
// identifier comes back: a shortcut may hold it for months.

/// How a shortcut remembers a note: by the stable ID the note carries (docs/02), else by its path.
public enum IntentNoteID: Hashable, Sendable {
    case stable(vault: UUID, id: String)
    case path(vault: UUID, path: String)

    public var vault: UUID {
        switch self {
        case .stable(let vault, _), .path(let vault, _): vault
        }
    }

    public var string: String {
        switch self {
        case .stable(let vault, let id): vault.uuidString + ":id:" + id
        case .path(let vault, let path): vault.uuidString + ":path:" + path
        }
    }

    public init?(_ string: String) {
        let parts = string.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, !parts[2].isEmpty, let vault = UUID(uuidString: parts[0]) else { return nil }
        switch parts[1] {
        case "id": self = .stable(vault: vault, id: parts[2])
        case "path": self = .path(vault: vault, path: parts[2])
        default: return nil
        }
    }
}

/// A note as Shortcuts shows it.
public struct IntentNote: Sendable, Equatable, Identifiable {
    public let id: IntentNoteID
    public let title: String
    /// The folder of the note (empty in the root of the vault).
    public let folder: String
}

extension VaultSession {
    /// The protected folders, or `nil` while it is not known which folders are protected (``isProtectionUnclear``):
    /// nothing is offered or written then. The journals with a lock are among them, open or closed.
    func foldersClosedToIntents() -> Set<String>? {
        refreshLockedFolders()
        return isProtectionUnclear ? nil : lockedFolders
    }

    /// The folders left out of Spotlight are left out here too; its main switch speaks only of Spotlight.
    nonisolated static func isOffered(
        _ path: String, closed: Set<String>, settings: SpotlightSettings
    ) -> Bool {
        let folders = SpotlightSettings(excludedFolders: settings.excludedFolders)
        return SpotlightPlanner.isIndexable(path: path, lockedFolders: closed, settings: folders)
    }

    private func offeredCandidates(_ settings: SpotlightSettings) async -> [QuickOpenCandidate] {
        guard let closed = foldersClosedToIntents() else { return [] }
        let candidates = await quickOpenCandidates()
        return await OffMain.job {
            candidates.filter { Self.isOffered($0.path, closed: closed, settings: settings) }
        }.value
    }

    /// The notes that fit `query`, the best first, ranked like Quick Open. An empty query lists the notes opened last,
    /// then the others by title.
    public func intentNotes(
        matching query: String, settings: SpotlightSettings = SpotlightSettings(), limit: Int = 30
    ) async -> [IntentNote] {
        let model = QuickOpenModel(
            candidates: await offeredCandidates(settings), recents: recentPaths, limit: limit)
        model.query = query
        return await described(model.results.map { ($0.path, $0.title) })
    }

    /// The notes of identifiers that are there and offered; the others are left out.
    public func intentNotes(
        with ids: [IntentNoteID], settings: SpotlightSettings = SpotlightSettings()
    ) async -> [IntentNote] {
        let known = Dictionary(
            await offeredCandidates(settings).map { (VaultPath.normalized($0.path), $0) },
            uniquingKeysWith: { first, _ in first })
        var notes: [IntentNote] = []
        for id in ids {
            guard let path = await path(of: id), let candidate = known[VaultPath.normalized(path)],
                isPlainOnDisk(candidate.path)
            else { continue }
            notes.append(
                IntentNote(id: id, title: candidate.title, folder: VaultPath.parent(of: candidate.path)))
        }
        return notes
    }

    func described(_ notes: [(path: String, title: String)]) async -> [IntentNote] {
        var result: [IntentNote] = []
        for note in notes where isPlainOnDisk(note.path) {
            var id = IntentNoteID.path(vault: vault.id, path: note.path)
            // An ID that a copy of the note shares names neither of them.
            if let stable = try? await index?.note(atPath: note.path)?.stableID, await path(ofStableID: stable) != nil {
                id = .stable(vault: vault.id, id: stable)
            }
            result.append(IntentNote(id: id, title: note.title, folder: VaultPath.parent(of: note.path)))
        }
        return result
    }

    private func path(ofStableID id: String) async -> String? {
        guard let notes = try? await index?.notes(stableID: id), notes.count == 1 else { return nil }
        return notes[0].path
    }

    private func path(of id: IntentNoteID) async -> String? {
        guard id.vault == vault.id else { return nil }
        switch id {
        case .stable(_, let stable): return await path(ofStableID: stable)
        case .path(_, let path): return path
        }
    }

    /// Whether the note is a plain file now. The tree may not know yet that it was locked: its title would be offered,
    /// and a write would make a plain note again.
    func isPlainOnDisk(_ path: String) -> Bool { Self.isPlainOnDisk(path, in: vault) }

    nonisolated static func isPlainOnDisk(_ path: String, in vault: Vault) -> Bool {
        guard let url = try? vault.url(for: path) else { return false }
        let files = FileManager.default
        return files.fileExists(atPath: url.path)
            && !files.fileExists(atPath: url.path + "." + LockedFile.pathExtension)
    }

    /// The path of a note an intent may use now.
    /// - Throws: ``NoteIntentFailure/protectionUnclear``, or ``NoteIntentFailure/noteGone`` for a note that is not
    ///   there as a plain note, is protected or lies in an excluded folder (which of them is not said).
    func usablePath(of id: IntentNoteID, _ settings: SpotlightSettings) async throws -> String {
        let path = await path(of: id)
        guard let closed = foldersClosedToIntents() else { throw NoteIntentFailure.protectionUnclear }
        guard let path, Self.isOffered(path, closed: closed, settings: settings),
            isPlainOnDisk(path)
        else { throw NoteIntentFailure.noteGone }
        return path
    }

    // MARK: Folders and templates

    /// The folders a shortcut may put a note into.
    public func intentFolders(settings: SpotlightSettings = SpotlightSettings()) -> [String] {
        guard let closed = foldersClosedToIntents() else { return [] }
        return allFolders.filter { Self.isOffered(VaultPath.join($0, "a.md"), closed: closed, settings: settings) }
    }

    /// The templates a shortcut may use, by path.
    public func intentTemplates(settings: SpotlightSettings = SpotlightSettings()) -> [String] {
        guard let closed = foldersClosedToIntents() else { return [] }
        return templates.map(\.path).filter { Self.isOffered($0, closed: closed, settings: settings) }
    }

    func usableFolder(_ folder: String, _ settings: SpotlightSettings) throws -> String {
        guard foldersClosedToIntents() != nil else { throw NoteIntentFailure.protectionUnclear }
        let key = VaultPath.folded(folder)
        // The tree may not know yet that the folder went away, and a write would make it again.
        var isFolder: ObjCBool = false
        guard let known = intentFolders(settings: settings).first(where: { VaultPath.folded($0) == key }),
            let url = try? vault.url(for: known),
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue
        else { throw NoteIntentFailure.folderGone }
        return known
    }

    func usableTemplate(_ template: String, _ settings: SpotlightSettings) throws -> String {
        guard foldersClosedToIntents() != nil else { throw NoteIntentFailure.protectionUnclear }
        guard let known = resolveTemplate(template)?.path, isPlainOnDisk(known),
            intentTemplates(settings: settings).contains(known)
        else { throw NoteIntentFailure.templateGone }
        return known
    }

    // MARK: Writing and opening

    /// Adds `text` as the last paragraph of a note, through the editor of the window that has it open.
    /// - Returns: the path of the note.
    @discardableResult
    public func intentAppend(
        _ text: String, to id: IntentNoteID, settings: SpotlightSettings = SpotlightSettings()
    ) async throws -> String {
        let text = text.trimmingCharacters(in: .newlines)
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { throw NoteIntentFailure.empty }
        return try await intentAppend(line: text, to: id, settings, asParagraph: true)
    }

    /// Adds `line` at the end of a note.
    func intentAppend(
        line: String, to id: IntentNoteID, _ settings: SpotlightSettings, asParagraph: Bool = false
    ) async throws -> String {
        let path = try await usablePath(of: id, settings)
        let (writer, edited) = intentWriter(of: path)
        do {
            if let edited {
                try await Self.savedChange(of: edited) {
                    try await writer.appendLine(line, to: path, asParagraph: asParagraph)
                }
            } else {
                try await appendLine(line, to: path, asParagraph: asParagraph)
            }
        } catch let failure as NoteIntentFailure {
            throw failure
        } catch QuickCaptureError.locked {
            throw NoteIntentFailure.locked
        } catch {
            // A mark may have come since the note was looked up.
            throw writer.isProtectionUnclear(of: VaultPath.parent(of: path))
                ? NoteIntentFailure.protectionUnclear : .failed
        }
        writer.saveOpenNote()
        return path
    }

    /// The session that has the note at `path` in an editor, with the editor, else this one.
    func intentWriter(of path: String) -> (session: VaultSession, note: OpenNote?) {
        let key = VaultPath.normalized(path)
        for session in [self] + siblingSessions() {
            let open = ([session.openNote].compactMap { $0 } + session.unsavedClosedNotes)
                .first { VaultPath.normalized($0.path) == key }
            if let open { return (session, open) }
        }
        return (self, nil)
    }

    /// Makes `change` in the editor of an open note and saves it: the app may sleep before the editor saves by itself.
    /// A change that did not reach the file is taken back, so that a shortcut run again does not add it twice.
    /// - Throws: ``NoteIntentFailure/notSaved`` when the note cannot be saved; its text is as it was then.
    static func savedChange(of note: OpenNote, _ change: () async throws -> Void) async throws {
        note.flushNow()
        guard !note.isDirty, note.conflict == nil, !note.writeBlocked else { throw NoteIntentFailure.notSaved }
        let before = note.editor.text
        try await change()
        let changed = note.editor.text
        note.flushNow()
        guard note.isDirty else { return }
        if note.editor.text == changed { note.editor.applyTextChange(to: before) }
        throw NoteIntentFailure.notSaved
    }

    /// Opens a note a shortcut remembers.
    /// - Returns: the path of the note.
    @discardableResult
    public func intentOpenNote(
        _ id: IntentNoteID, settings: SpotlightSettings = SpotlightSettings()
    ) async throws -> String {
        let path = try await usablePath(of: id, settings)
        open(path)
        return path
    }
}
