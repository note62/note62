import Foundation
import IndexKit
import LockKit
import TasksKit
import VaultKit

/// Why a quick capture (docs/09, "Rychlé zachycení") wrote nothing.
public enum QuickCaptureError: Error, Equatable, Sendable {
    /// There was nothing to capture (empty text, no image, no page).
    case empty
    /// The target is a protected (locked) note or folder: a capture never writes plain text into it.
    case locked
    /// The data could not be stored; `message` is the description of the system.
    case failed(message: String)
}

/// What a capture made in the vault.
public struct CapturedNote: Equatable, Sendable {
    /// Vault path of the note that holds the capture.
    public let path: String
    /// Vault paths of the attachments stored next to it (empty for a text).
    public let attachments: [String]
}

/// What a scan of a document is stored as.
public enum ScanFormat: Sendable, Equatable {
    /// One PDF with a page for every scanned page.
    case pdf
    /// One image for every scanned page.
    case images
}

/// The rules of the quick capture (docs/09): where it writes and what the text of the new note is. The functions
/// of ``VaultSession`` below do the writing; these are pure, so they are tested without a vault.
public enum QuickCapture {
    /// The folder of the capture when the vault has no folder with the role Inbox (the default of the agent tools).
    public static let fallbackInboxFolder = "Inbox"
    /// The note that collects the tasks of the capture, in the Inbox folder (the same one the agent tool
    /// `add_task` uses).
    public static let tasksNote = "Tasks.md"

    /// The longest title taken from a text.
    static let titleLimit = 60

    /// The title of a note made from `text`: its first line with the Markdown marks of a heading, a list or a task
    /// dropped, shortened to ``titleLimit`` characters. `fallback` when nothing usable is left.
    public static func title(from text: String, fallback: String) -> String {
        for line in text.split(whereSeparator: \.isNewline) {
            var title = line.trimmingCharacters(in: .whitespaces)
            title = String(title.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)
            for mark in ["- [ ] ", "- [x] ", "- [X] ", "- ", "* ", "+ "] where title.hasPrefix(mark) {
                title = String(title.dropFirst(mark.count)).trimmingCharacters(in: .whitespaces)
                break
            }
            let clean = VaultSession.fileName(forTitle: title)
            if !clean.isEmpty { return String(clean.prefix(titleLimit)).trimmingCharacters(in: .whitespaces) }
        }
        return fallback
    }

    /// The task line for `text`: one open task (`- [ ] text`), the line breaks of the text turned into spaces.
    /// `nil` when nothing is left or the line is not a task for `TasksKit`.
    public static func taskLine(from text: String) -> String? {
        let one = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        guard !one.isEmpty, let item = TaskItem.parse(line: "- [ ] " + one), item.state == .open else { return nil }
        return item.source
    }

    /// What is left of a draft after `sent` was written while the user kept typing: the text typed after `sent`, or
    /// the whole `current` draft when it does not start with `sent` (nothing is dropped). `close` says the draft is
    /// empty, so its sheet or popover can close.
    public static func draft(after sent: String, current: String) -> (text: String, close: Bool) {
        if current == sent { return ("", true) }
        let rest =
            current.hasPrefix(sent)
            ? String(current.dropFirst(sent.count)).drop(while: \.isNewline).description : current
        return (rest, rest.isEmpty)
    }

    /// `current` with `line` added as the last line.
    /// With `asParagraph` an empty line separates it from the text before, so that it does not continue a list or a
    /// paragraph.
    public static func appending(_ line: String, to current: String, asParagraph: Bool = false) -> String {
        if current.isEmpty { return line + "\n" }
        var start = current + (current.hasSuffix("\n") ? "" : "\n")
        if asParagraph, !start.hasSuffix("\n\n") { start += "\n" }
        return start + line + "\n"
    }
}

extension VaultSession {
    /// The folder the quick capture writes to: the folder with the role Inbox, else a folder called `Inbox` (made
    /// when the first capture is written).
    public var captureFolder: String {
        vault.folder(for: .inbox) ?? QuickCapture.fallbackInboxFolder
    }

    /// Stores `text` as a new note in the Inbox folder, named after its first line (`fallbackTitle` when it has no
    /// usable one). The note is not opened: a capture must not take the screen from what the user is doing.
    @discardableResult
    public func captureToInbox(_ text: String, fallbackTitle: String) async throws -> CapturedNote {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw QuickCaptureError.empty }
        let title = QuickCapture.title(from: text, fallback: fallbackTitle)
        return CapturedNote(path: try await writeCapturedNote(title: title, text: text), attachments: [])
    }

    /// Adds one open task to `Tasks.md` in the Inbox folder (created when it is missing), as the last line. The
    /// note is changed through its editor when it is open, so nothing typed there is lost.
    /// - Returns: the path of the note.
    @discardableResult
    public func captureTask(_ text: String) async throws -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw QuickCaptureError.empty }
        guard let line = QuickCapture.taskLine(from: text) else { throw QuickCaptureError.failed(message: "") }
        let path = VaultPath.join(captureFolder, QuickCapture.tasksNote)
        return try await appendLine(line, to: path)
    }

    /// Adds one open task as the last line of the note at `path`, which must exist or be creatable by a write.
    /// - Returns: the path of the note.
    @discardableResult
    func captureTask(_ text: String, appendingTo path: String) async throws -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw QuickCaptureError.empty }
        guard let line = QuickCapture.taskLine(from: text) else { throw QuickCaptureError.failed(message: "") }
        return try await appendLine(line, to: path)
    }

    /// Adds one open task to today's daily note (created without opening it) when the daily notes are on, else to
    /// `Tasks.md` in the Inbox folder like ``captureTask(_:)``. A locked daily note or folder is never written as
    /// plain text.
    /// - Returns: the path of the note.
    @discardableResult
    public func captureTaskToToday(_ text: String) async throws -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw QuickCaptureError.empty }
        vault.refreshFolderRoles(replayingMoves: false)
        applyFolderRoles(to: loadedSettings)
        guard dailyNotesEnabled else { return try await captureTask(text) }
        guard let line = QuickCapture.taskLine(from: text) else { throw QuickCaptureError.failed(message: "") }
        let planned = DailyNote.path(for: now(), settings: settings)
        try requirePlainFolder(VaultPath.parent(of: planned))
        guard let path = await openDailyNote(reveal: false), path == planned else {
            throw QuickCaptureError.failed(message: "")
        }
        return try await appendLine(line, to: path)
    }

    /// Writes `line` as the last line of the note at `path`: through its editor when it is open (nothing typed there
    /// is lost), else through the file.
    @discardableResult
    func appendLine(_ line: String, to path: String, asParagraph: Bool = false) async throws -> String {
        let folder = VaultPath.parent(of: path)
        try requirePlainFolder(folder)
        guard !isLockedPath(path),
            root.item(at: path + "." + LockedFile.pathExtension) == nil
        else { throw QuickCaptureError.locked }
        guard !isHeldByMove(path), !isHeldByMove(folder) else {
            throw QuickCaptureError.failed(message: "")
        }
        let key = VaultPath.normalized(path)
        // A stopped session (another vault opened while the capture sheet stayed) has closed its editors: they take
        // text and never write it, so the line goes to the file.
        let editors = isStopped ? [] : [openNote].compactMap { $0 } + unsavedClosedNotes
        let editor = editors.first { VaultPath.normalized($0.path) == key }
        if let editor {
            let updated = QuickCapture.appending(line, to: editor.editor.text, asParagraph: asParagraph)
            guard editor.editor.applyTextChange(to: updated) else { throw QuickCaptureError.failed(message: "") }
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
                let appended = QuickCapture.appending(line, to: current, asParagraph: asParagraph)
                // A note the line creates gets its stable ID (docs/02, "New notes").
                let text = created ? StableNoteID.newNote(appended) : appended
                try vault.writeNote(text, to: path, ifUnchangedFrom: current)
            }.value
        } catch {
            throw QuickCaptureError.failed(message: (error as NSError).localizedDescription)
        }
        await handle([.changed(path)])
        return path
    }

    /// Stores an image (a photo) as an attachment of a new note in the Inbox folder; the note holds its link. The
    /// attachment is named by the rules of the vault (docs/05), after the note.
    @discardableResult
    public func capturePhoto(_ data: Data, fileExtension: String, title: String) async throws -> CapturedNote {
        guard !data.isEmpty else { throw QuickCaptureError.empty }
        return try await captureAttachments([(data, fileExtension)], title: title)
    }

    /// Stores the pages of a scan as attachments of a new note in the Inbox folder: one PDF, or one image per page.
    /// `pages` are the images of the pages in the order of the document (JPEG or PNG data).
    @discardableResult
    public func captureScan(
        pages: [Data], title: String, format: ScanFormat = .pdf, imageExtension: String = "jpg"
    ) async throws -> CapturedNote {
        let pages = pages.filter { !$0.isEmpty }
        guard !pages.isEmpty else { throw QuickCaptureError.empty }
        switch format {
        case .pdf:
            // Decoding and drawing the pages of a big scan takes long: not on the main actor.
            guard let pdf = await OffMain.job({ ScanPDF.make(from: pages) }).value else {
                throw QuickCaptureError.failed(message: String(localized: "The scan could not be turned into a PDF."))
            }
            return try await captureAttachments([(pdf, "pdf")], title: title)
        case .images:
            return try await captureAttachments(pages.map { ($0, imageExtension) }, title: title)
        }
    }

    // MARK: - Writing

    /// - Throws: ``QuickCaptureError/locked`` for a protected folder, ``QuickCaptureError/failed(message:)`` when it is
    ///   not known whether it is one.
    func requirePlainFolder(_ folder: String) throws {
        refreshLockedFolders()
        guard !isInLockedFolder(folder) else { throw QuickCaptureError.locked }
        guard !isProtectionUnclear(of: folder) else {
            throw QuickCaptureError.failed(message: Self.unclearProtectionMessage)
        }
    }

    /// A new note `title` in the Inbox folder whose text is the links of the stored `files` and then `extraText`
    /// (a transcript): the files are stored first, so a failed store leaves no empty note behind.
    func captureAttachments(
        _ files: [(data: Data, fileExtension: String)], title: String, extraText: String? = nil
    ) async throws -> CapturedNote {
        try await captureSources(
            files.map { .image($0.data, fileExtension: $0.fileExtension) }, title: title, extraText: extraText)
    }

    func captureSources(
        _ sources: [AttachmentSource], title: String, extraText: String? = nil, folder: String? = nil
    ) async throws -> CapturedNote {
        let folder = folder ?? captureFolder
        // The attachments of a protected folder would lie next to its encrypted notes in plain form.
        try requirePlainFolder(folder)
        let name = QuickCapture.title(from: title, fallback: title)
        let futureNote = VaultPath.join(folder, VaultSession.fileName(forTitle: name) + ".md")
        attachmentFailure = nil
        let stored = storeAttachments(sources, forNote: futureNote)
        guard stored.count == sources.count else {
            let message = attachmentFailure?.message ?? ""
            #if os(iOS)
            // The capture shows the failure itself; the alert of the note must not repeat it.
            attachmentFailure = nil
            #endif
            throw QuickCaptureError.failed(message: message)
        }
        let links = stored.map { AttachmentLink.text(for: $0, from: futureNote, style: attachmentLinkStyle) }
        let text = VoiceNote.noteText(links: links, transcript: extraText)
        let path = try await writeCapturedNote(title: name, text: text, folder: folder)
        return CapturedNote(path: path, attachments: stored)
    }

    /// Writes a new note into `folder` (the Inbox folder by default; a number is added to a taken name) and shows it
    /// in the tree.
    func writeCapturedNote(
        title: String, text: String, folder: String? = nil, fileExtension: String = "md", encrypting: Bool = true,
        verbatim: Data? = nil
    ) async throws -> String {
        let folder = folder ?? captureFolder
        guard !isHeldByMove(folder) else { throw QuickCaptureError.failed(message: "") }
        refreshLockedFolders()
        guard !isProtectionUnclear(of: folder) else {
            throw QuickCaptureError.failed(message: Self.unclearProtectionMessage)
        }
        // A protected Inbox: the note is encrypted, and never written as plain text when the keys cannot be read.
        // A file that is not a note (a diagram, a CSV) is plain in a locked folder too, like any attachment.
        guard let key = encrypting ? keyForNewNote(in: folder) : .some(nil) else {
            throw QuickCaptureError.locked
        }
        let vault = vault
        let path = await OffMain.job {
            Self.writeNewNote(
                vault: vault, name: title, folder: folder, text: text, key: key, fileExtension: fileExtension,
                verbatim: verbatim)
        }.value
        guard let path else { throw QuickCaptureError.failed(message: "") }
        await handle([.changed(path)])
        return path
    }
}
