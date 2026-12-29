import EditorKit
import Foundation
import IndexKit
import LockKit
import TasksKit
import VaultKit

/// What the App Intents (Shortcuts, Siri) do in a vault (docs/10). A thin layer over the writes the session already
/// has; the rules are in ``NoteIntentPlanner``.
///
/// Note for the merge with the quick capture (issue #339): `addToInbox` and `addTask` write the same things as
/// `captureToInbox` and `captureTask` there (a note in the Inbox folder, a line in `Tasks.md` there). Once that is on
/// `main`, these two should call it and this file keeps only `createNote` and `openDaily`.
extension VaultSession {
    /// The folder of the capture: the folder with the role Inbox, else a folder called `Inbox`.
    var intentInboxFolder: String {
        vault.folder(for: .inbox) ?? NoteIntentPlanner.fallbackInboxFolder
    }

    /// Makes a note called `title` with `text` and opens it ("New note"). It goes to `folder`, else to the folder the
    /// `template` names, else to the Inbox folder. With a template `text` follows as the last paragraph.
    /// - Returns: the path of the note.
    @discardableResult
    public func intentCreateNote(
        title: String, text: String, folder chosen: String? = nil, template: String? = nil,
        settings: SpotlightSettings = SpotlightSettings()
    ) async throws -> String {
        let chosen = chosen.flatMap { $0.isEmpty ? nil : $0 }
        let picked = try chosen.map { try usableFolder($0, settings) }
        let name = NoteIntentPlanner.title(from: title, fallback: "")
        let named = name.isEmpty ? NoteIntentPlanner.title(from: text, fallback: "") : name
        guard !named.isEmpty else { throw NoteIntentFailure.empty }
        let folder = picked ?? intentInboxFolder
        refreshLockedFolders()
        if let template, !template.isEmpty {
            let source = try usableTemplate(template, settings)
            guard let closed = foldersClosedToIntents() else { throw NoteIntentFailure.protectionUnclear }
            let made = await makeNote(
                fromTemplate: source, named: named, in: folder, folderPicked: picked != nil,
                adding: text.trimmingCharacters(in: .whitespacesAndNewlines),
                allowing: { Self.isOffered(VaultPath.join($0, "a.md"), closed: closed, settings: settings) })
            switch made {
            case .success(let path): return path
            case .failure(.keysUnavailable): throw NoteIntentFailure.locked
            case .failure(.protectionUnclear): throw NoteIntentFailure.protectionUnclear
            case .failure(.folderNotAllowed): throw NoteIntentFailure.folderGone
            case .failure: throw NoteIntentFailure.failed
            }
        }
        guard keyForNewNote(in: folder) != nil else {
            throw isProtectionUnclear(of: folder) ? NoteIntentFailure.protectionUnclear : .locked
        }
        guard
            let path = await createNote(
                named: named, in: folder, text: NoteIntentPlanner.noteText(title: named, text: text))
        else { throw NoteIntentFailure.failed }
        return path
    }

    /// Stores `text` as a new note in the Inbox folder, named after its first line, with `id` as its stable ID. The
    /// note is not opened. `willWrite` gets its path and bytes right before the write, which it stops by throwing.
    /// - Returns: the path of the note.
    @discardableResult
    public func intentAddToInbox(
        _ text: String, id: UUID = UUID(), willWrite: @escaping @Sendable (String, Data) throws -> Void = { _, _ in }
    ) async throws -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw NoteIntentFailure.empty }
        let folder = intentInboxFolder
        guard !isHeldByMove(folder) else { throw NoteIntentFailure.failed }
        refreshLockedFolders()
        // A locked Inbox: the note is encrypted, and never written as plain text when the keys cannot be read.
        guard let key = keyForNewNote(in: folder) else {
            throw isProtectionUnclear(of: folder) ? NoteIntentFailure.protectionUnclear : .locked
        }
        let title = NoteIntentPlanner.title(from: text, fallback: "Inbox")
        let vault = vault
        let path = await OffMain.job {
            Self.writeNewNote(
                vault: vault, name: title, folder: folder, text: text, key: key, id: id, willWrite: willWrite)
        }.value
        guard let path else { throw NoteIntentFailure.failed }
        await handle([.changed(path)])
        return path
    }

    /// Adds one open task as the last line of `note`, without one to `Tasks.md` in the Inbox folder (made when it is
    /// missing). A note that is open is changed through its editor, so nothing typed there is lost.
    /// - Returns: the path of the note.
    @discardableResult
    public func intentAddTask(
        _ text: String, due: TaskDate? = nil, priority: TaskPriority? = nil, tag: String? = nil,
        note: IntentNoteID? = nil, settings: SpotlightSettings = SpotlightSettings()
    ) async throws -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw NoteIntentFailure.empty }
        guard let line = NoteIntentPlanner.taskLine(from: text, due: due, priority: priority, tag: tag) else {
            throw NoteIntentFailure.failed
        }
        if let note { return try await intentAppend(line: line, to: note, settings) }
        return try await intentAddTask(line: line)
    }

    private var intentTasksPath: String { VaultPath.join(intentInboxFolder, NoteIntentPlanner.tasksNote) }

    /// How many times the note with the tasks of the Inbox has exactly this line.
    /// - Throws: when the note is there and cannot be read: that is not "no such line".
    func intentTaskCount(of line: String) throws -> Int {
        let path = intentTasksPath
        guard let text = currentText(ofNote: path) else {
            let isThere = FileManager.default.fileExists(atPath: try vault.url(for: path).path)
            if isThere { throw NoteIntentFailure.failed }
            return 0
        }
        return text.split(whereSeparator: \.isNewline).count { $0 == line }
    }

    /// Adds the finished line of a task to `Tasks.md` in the Inbox folder.
    @discardableResult
    func intentAddTask(line: String) async throws -> String {
        let folder = intentInboxFolder
        let path = intentTasksPath
        refreshLockedFolders()
        guard !isProtectionUnclear(of: folder) else { throw NoteIntentFailure.protectionUnclear }
        guard !isInLockedFolder(folder), !isLockedPath(path),
            root.item(at: path + "." + LockedFile.pathExtension) == nil
        else { throw NoteIntentFailure.locked }
        guard !isHeldByMove(path), !isHeldByMove(folder) else { throw NoteIntentFailure.failed }
        // The editor may be the one of another window, or of the window under the icon in the menu bar.
        if let editor = intentWriter(of: path).note {
            try await Self.savedChange(of: editor) {
                let updated = NoteIntentPlanner.appending(line, to: editor.editor.text)
                guard editor.editor.applyTextChange(to: updated) else { throw NoteIntentFailure.failed }
            }
            return path
        }
        let vault = vault
        do {
            try await OffMain.job {
                let current: String
                var created = false
                do { current = try vault.readNote(at: path) } catch VaultError.notFound {
                    (current, created) = ("", true)
                }
                let appended = NoteIntentPlanner.appending(line, to: current)
                // A note the line creates gets its stable ID (docs/02, "New notes").
                let text = created ? StableNoteID.newNote(appended) : appended
                try vault.writeNote(text, to: path, ifUnchangedFrom: current)
            }.value
        } catch {
            throw NoteIntentFailure.failed
        }
        await handle([.changed(path)])
        return path
    }

    /// Opens the daily note of `date`, today by default (made when it does not exist).
    /// - Returns: the path of the note.
    @discardableResult
    public func intentOpenDaily(for date: Date? = nil) async throws -> String {
        vault.refreshFolderRoles(replayingMoves: false)
        guard !vault.folderRoles.isUnused(.journal) else { throw NoteIntentFailure.dailyNotesOff }
        guard let path = await openDailyNote(for: date) else {
            let folder = VaultPath.parent(of: DailyNote.path(for: date ?? now(), settings: settings))
            throw isProtectionUnclear(of: folder) ? NoteIntentFailure.protectionUnclear : .failed
        }
        return path
    }
}
