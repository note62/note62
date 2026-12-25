import EditorKit
import Foundation
import IndexKit
import Observation
import VaultKit

/// What the window under the icon in the menu bar writes (docs/09, "Ikona v menubaru"): the editor of the quick note and
/// the field of a task. The rules are in ``CaptureDesk``; this holds the state and no view, so it is tested without
/// windows.
@MainActor @Observable
public final class CaptureDeskModel {
    public enum State {
        case loading
        case ready(OpenNote)
        case noVault
        case locked
        /// The note could not be read; the message is empty when the system gave none.
        case failed(String)
    }

    public private(set) var state = State.loading
    /// Whether a vault is set for the desk (observed, so a view that needs the vault, such as the tags of the quick
    /// task, loads again when it appears).
    public private(set) var hasVault = false
    /// The path of the note the desk shows now (not the target of the setting, which can name another day's note).
    public var shownPath: String? {
        if case .ready(let note) = state { note.path } else { nil }
    }
    /// Called when a note was loaded and the cursor placed: the window takes the keyboard for the editor then.
    @ObservationIgnored public var onNoteShown: (@MainActor () -> Void)?
    /// Whether the note that is loading takes the caret once it is shown. It is read when the load ends, so a caret
    /// asked elsewhere meanwhile stays there.
    @ObservationIgnored public var takesFocus = true
    /// What is typed in the field of a new task and not added, by vault. It outlives the window (docs/09); it is in
    /// memory only, so not the quit of the app.
    private var taskDrafts: [UUID: String] = [:]
    /// The vaults a task of the field is being written to. Like the draft, it outlives the window.
    @ObservationIgnored private var addingTasks: Set<UUID> = []
    @ObservationIgnored private var session: VaultSession?
    /// Notes whose last write failed when the desk closed, by vault and path: the same path in another vault is
    /// another note. They stay until they are written.
    @ObservationIgnored private var unsaved: [String: OpenNote] = [:]
    /// Counts the loads and closes: a load that finishes after a newer one started is dropped.
    @ObservationIgnored private var generation = 0
    /// Follows the changes of the vault while a note is shown (``watchDisk(of:in:)``).
    @ObservationIgnored private var watchTask: Task<Void, Never>?

    public init() {}

    private static func key(_ session: VaultSession, path: String) -> String {
        session.vault.id.uuidString + "|" + VaultPath.normalized(path)
    }

    /// Takes the vault for new tasks without showing a note (the note part of the window is off).
    public func attach(_ session: VaultSession?) {
        close()
        self.session = session
        hasVault = session != nil
        if session == nil { state = .noVault }
    }

    /// Opens the note of `session`. A repeated call replaces the editor (after the vault was changed).
    public func load(from session: VaultSession?, target: CaptureDesk.Target = .capture) async {
        close()
        let mine = generation
        guard let session else {
            // No target: a task must not go to the vault used before.
            self.session = nil
            hasVault = false
            state = .noVault
            return
        }
        self.session = session
        hasVault = true
        state = .loading
        do {
            let path = try await session.deskNotePath(for: target)
            let key = Self.key(session, path: path)
            let note: OpenNote
            // A text that could not be written when the desk closed is kept and shown again, never dropped.
            if let kept = unsaved[key] {
                kept.flushNow()
                // The note is the active editor's again (a failed close keeps it anew): it is not retained twice,
                // and a closed one is never shown again.
                unsaved[key] = nil
                if kept.isDirty {
                    note = kept
                } else {
                    note = try await session.openCaptureDeskNote(at: path)
                }
            } else {
                note = try await session.openCaptureDeskNote(at: path)
            }
            // A newer load or a close came meanwhile: this note was never shown, nothing typed is lost.
            guard generation == mine else { return }
            state = .ready(note)
            watchDisk(of: note, in: session)
            guard takesFocus else { return }
            // The cursor goes to the end of the text (after a final line break: on the empty line), and the editor
            // gets the keyboard.
            focusNote()
        } catch QuickCaptureError.locked {
            if generation == mine { state = .locked }
        } catch QuickCaptureError.failed(let message) {
            if generation == mine { state = .failed(message) }
        } catch {
            if generation == mine { state = .failed("") }
        }
    }

    /// Writes what is typed and lets the editor go (the popover closes, the vault changes). A note that cannot be
    /// written is kept for the next opening of the same vault.
    public func close() {
        generation += 1
        watchTask?.cancel()
        watchTask = nil
        if case .ready(let note) = state, !note.close(), let session {
            unsaved[Self.key(session, path: note.path)] = note
        }
        state = .loading
        // No target until a load has resolved one: a task must not go to the vault used before.
        session = nil
        hasVault = false
    }

    /// The note is about to be shown in a window: what is typed is written first (the window reads the file, so it
    /// would show the old text, or find no file for a new note), then the desk lets go.
    /// - Returns: the path of the note the desk showed, `nil` when it showed none.
    public func finishForOpening() -> String? {
        let path = shownPath
        close()
        return path
    }

    /// The app quits: what is typed is written now, on this thread (the popover does not close first). Text that
    /// cannot be written goes to a copy beside the note (`finally`: also text that disagrees with the file).
    /// - Returns: the names of the notes whose text could be kept nowhere (not in the file, not in a copy): quitting
    ///   discards it. They stay open, so the text is still there when the user decides not to quit.
    @discardableResult
    public func flushForQuit() -> [String] {
        var lost: [String] = []
        func name(_ note: OpenNote) -> String { (VaultPath.name(of: note.path) as NSString).deletingPathExtension }
        for (key, note) in unsaved {
            if note.close(finally: true) {
                unsaved[key] = nil
            } else if !lost.contains(name(note)) {
                lost.append(name(note))
            }
        }
        if case .ready(let note) = state {
            if note.close(finally: true) {
                // Kept in the file or in a copy: the desk is closed, a later opening reads the note again.
                close()
            } else if !lost.contains(name(note)) {
                lost.append(name(note))
            }
        }
        return lost
    }

    /// Shows a change of the quick note from outside (synchronization, the main window, another app) in the open
    /// editor: the text is read again and handed to the editor like a change of the file in a window (a note without
    /// unsaved changes shows the new text, otherwise it is merged or the user is asked).
    private func watchDisk(of note: OpenNote, in session: VaultSession) {
        watchTask?.cancel()
        let changes = session.changes()
        let vault = session.vault
        let path = note.path
        watchTask = Task { [weak self] in
            for await batch in changes {
                guard CaptureDesk.affects(batch, note: path) else { continue }
                let started = Date()
                let text = await OffMain.job { try? vault.readNote(at: path) }.value
                // The desk was closed or reloaded meanwhile, or the file is gone: nothing to show.
                guard !Task.isCancelled, let text, let self, case .ready(let shown) = self.state, shown === note
                else { continue }
                note.diskDidChange(text, readStartedAt: started)
            }
        }
    }

    public func taskDraft(for vault: UUID) -> String { taskDrafts[vault] ?? "" }

    public func setTaskDraft(_ text: String, for vault: UUID) {
        taskDrafts[vault] = text.isEmpty ? nil : text
    }

    /// The task `sent` was written: it leaves the field, what was typed meanwhile stays.
    public func taskWasAdded(_ sent: String, for vault: UUID) {
        setTaskDraft(QuickCapture.draft(after: sent, current: taskDraft(for: vault)).text, for: vault)
    }

    /// The session a task added now is written to; read before the write, so the note it went to is opened in that
    /// vault even when the user switches windows meanwhile.
    public var writingSession: VaultSession? { session }

    /// Adds a task to the note `target` names: the path of the note, or why not (`.empty` is not an error to show).
    /// While one is being written to the vault, another is `.empty`: nothing is written and the field stays, so a
    /// window opened again with the same line cannot add it twice.
    public func addTask(_ text: String, to target: QuickTaskTarget) async -> Result<String, QuickCaptureError> {
        guard let session else { return .failure(.failed(message: "")) }
        let vault = session.vault.id
        guard addingTasks.insert(vault).inserted else { return .failure(.empty) }
        defer { addingTasks.remove(vault) }
        do {
            return .success(try await session.captureTask(text, to: target))
        } catch let error as QuickCaptureError {
            return .failure(error)
        } catch {
            return .failure(.failed(message: ""))
        }
    }

    /// Changes when the tags of the vault may have changed: the vault was set, its index opened or it indexed
    /// notes. A view that shows the tags loads them again with it (observed through the session).
    public var tagsSource: [Int] {
        [hasVault ? 1 : 0, session?.index == nil ? 0 : 1, session?.indexRevision ?? 0]
    }

    /// The tags of the vault, the most used first, for completing `#` in the line of a task; empty without a vault
    /// or an index.
    public func knownTags() async -> [String] {
        guard let index = session?.index, let tags = try? await index.tags() else { return [] }
        return tags.sorted { ($0.noteCount, $1.name) > ($1.noteCount, $0.name) }.map(\.name)
    }

    /// Places the caret at the end of the shown note and gives the editor the keyboard.
    public func focusNote() {
        guard case .ready(let note) = state else { return }
        let end = CaptureDesk.endOfText(note.text)
        note.editor.place(
            line: EditorLine(end.line), word: nil, source: (line: EditorLine(end.line), column: end.column))
        onNoteShown?()
    }

    /// Adds a task to today's note; `nil` when it was written, else why not (`.empty` is not an error to show).
    public func addTask(_ text: String) async -> QuickCaptureError? {
        guard let session else { return .failed(message: "") }
        do {
            try await session.captureTaskToToday(text)
            return nil
        } catch let error as QuickCaptureError {
            return error
        } catch {
            return .failed(message: "")
        }
    }
}
