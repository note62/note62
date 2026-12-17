import EditorKit
import Foundation
import Observation
import VaultKit

/// What the desk under the icon in the menu bar shows (docs/09, "Ikona v menubaru"): the editor of `Capture.md`, or
/// the field of a task. The rules are in ``CaptureDesk``; this holds the state and no view, so it is tested without
/// windows.
@MainActor @Observable
public final class CaptureDeskModel {
    public enum Mode: Equatable, Sendable {
        case note
        case task
    }

    public enum State {
        case loading
        case ready(OpenNote)
        case noVault
        case locked
        /// The note could not be read; the message is empty when the system gave none.
        case failed(String)
    }

    public private(set) var state = State.loading
    public var mode = Mode.note
    /// When the note was last written by the desk (shown relatively in the status line).
    public var savedAt: Date?
    /// A selection is being moved to a new note: a second move waits until this one is done.
    public private(set) var isMoving = false
    /// The path of the note the desk shows now (not the target of the setting, which can name another day's note).
    public var shownPath: String? {
        if case .ready(let note) = state { note.path } else { nil }
    }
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

    /// Opens the note of `session`. A repeated call replaces the editor (after the vault was changed).
    public func load(from session: VaultSession?, target: CaptureDesk.Target = .capture) async {
        close()
        let mine = generation
        guard let session else {
            // No target: a task must not go to the vault used before.
            self.session = nil
            state = .noVault
            return
        }
        self.session = session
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
            // The cursor goes to the end of the text (after a final line break: on the empty line), and the editor
            // gets the keyboard.
            let lines = note.text.split(separator: "\n", omittingEmptySubsequences: false)
            let last = max(lines.count - 1, 0)
            note.editor.place(line: last, word: nil, source: (line: last, column: lines.last?.utf16.count ?? 0))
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

    /// Shows a change of `Capture.md` from outside (synchronization, the main window, another app) in the open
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

    /// Moves the selected text into a new note in the Inbox (named after its first line) and removes it from the
    /// desk. The note is written first and the text leaves the desk only after that, so nothing is lost.
    /// - Returns: the path of the new note; `nil` when nothing is selected or the note could not be written (the
    ///   text then stays where it is).
    public func moveSelectionToNewNote(fallbackTitle: String) async -> String? {
        guard !isMoving, case .ready(let note) = state, mode == .note, let session,
            let (range, text) = note.editor.selectedText()
        else { return nil }
        isMoving = true
        defer { isMoving = false }
        let title = CaptureDesk.newNoteTitle(from: text, fallback: fallbackTitle)
        let folder = session.captureFolder
        // The links of the text are relative to the note it is moved out of.
        let inlined = CaptureDesk.inliningReferences(in: text, range: range, of: note.text)
        let moved = CaptureDesk.rebasingRelativeLinks(
            in: inlined, from: note.path, to: VaultPath.join(folder, "x.md"))
        guard let path = await session.createNote(named: title, in: folder, text: moved, opening: false)
        else { return nil }
        // The desk may have been closed or reloaded meanwhile: then there is nothing to remove from.
        if case .ready(let shown) = state, shown === note { note.editor.removeText(in: range, expecting: text) }
        return path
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
