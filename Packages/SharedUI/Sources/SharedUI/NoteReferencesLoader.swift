import EditorKit
import Foundation
import SwiftUI

// What the Links views need of the open note besides the index (docs/09), shared by the Mac panel and the sheet of
// the iPhone and the iPad.

extension VaultSession {
    /// A view, a list of tasks, an attachment or a diagram source is shown, not a note. The editor of the last note
    /// can still be alive under a list of tasks, but what describes a note has nothing to say then.
    public var showsNonNote: Bool {
        openAttachmentPath != nil || taskView != nil || openView != nil || externalFile != nil
            || openNote?.isPlainText == true
    }
}

/// What the open note links to, read from its text (not from the index), so it follows the changes that are not saved
/// yet. It is computed off the main thread, and again when the tree of the vault or the aliases change. A change of
/// the text is followed after a short pause; the first reading of a note and a change of the vault are at once.
@MainActor
public final class NoteReferencesReader {
    /// What makes the references be read again.
    public struct Key: Equatable {
        let path: String?
        let text: String?
        let links: Int
        /// An attachment is shown instead of the note: the references are empty then, and come back with the note.
        let showsNonNote: Bool

        @MainActor
        public init(_ session: VaultSession) {
            path = session.openNote?.path
            text = session.openNote?.text
            links = session.linkRevision
            showsNonNote = session.showsNonNote
        }
    }

    private var loadedPath: String?
    private var loadedText: String?

    public init() {}

    /// The references of the open note; empty without one (nothing is open, or a locked note while the vault is
    /// locked). `nil` when the reading was overtaken (the task was cancelled or the note was closed meanwhile):
    /// what is shown stays.
    public func read(_ session: VaultSession) async -> NoteReferences? {
        await read(session) { await session.noteReferences(forText: $0, note: $1) }
    }

    /// `references` reads the text of a note (a test changes the window while it does).
    func read(
        _ session: VaultSession, references: (_ text: String, _ note: String) async -> NoteReferences
    ) async -> NoteReferences? {
        guard let note = session.openNote, !session.showsNonNote else {
            loadedPath = nil
            loadedText = nil
            return NoteReferences()
        }
        let text = note.text
        if loadedPath == note.path, loadedText != text { try? await Task.sleep(for: .milliseconds(200)) }
        guard !Task.isCancelled else { return nil }
        let found = await references(text, note.path)
        guard !Task.isCancelled, session.openNote === note else { return nil }
        loadedPath = note.path
        loadedText = text
        return found
    }
}

private struct NoteReferencesLoader: ViewModifier {
    let session: VaultSession
    @Binding var references: NoteReferences
    @State private var reader = NoteReferencesReader()

    func body(content: Content) -> some View {
        content.task(id: NoteReferencesReader.Key(session)) {
            if let found = await reader.read(session) { references = found }
        }
    }
}

/// Why the section of the backlinks has a text instead of its rows.
public enum BacklinksNotice: Equatable, Sendable {
    case indexing
    case noIndex
    case lockedNote
}

extension VaultSession {
    /// `loaded` says that the backlinks were read once, so a later indexing keeps them on screen.
    public func backlinksNotice(for path: String?, loaded: Bool) -> BacklinksNotice? {
        if indexState == .building && !loaded { return .indexing }
        if index == nil { return .noIndex }
        if let path, root.item(at: path)?.isLocked == true { return .lockedNote }
        return nil
    }
}

/// Takes the editor and, when it is shown, the preview to a line of the open note (a heading of the outline, the
/// place of a link).
@MainActor
public func revealInNote(line: EditorLine, session: VaultSession, mode: ViewMode, host: PreviewHost) {
    revealInNote(line: line, session: session, mode: mode) { host.controller.scroll(toLine: $0) }
}

@MainActor
func revealInNote(line: EditorLine, session: VaultSession, mode: ViewMode, scrollPreview: (Double) -> Void) {
    session.openNote?.editor.reveal(line: line)
    if mode != .editor { scrollPreview(Double(line.value)) }
}

extension View {
    public func loadingNoteReferences(of session: VaultSession, into references: Binding<NoteReferences>) -> some View {
        modifier(NoteReferencesLoader(session: session, references: references))
    }
}
