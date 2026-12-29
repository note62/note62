import AppKit
import SharedUI

/// The command "Attachment…" (slash menu, Insert menu, palette; docs/03): asks for files, stores them the way pasted
/// and dropped files are stored and writes their links at the caret. Images and PDFs can be shown in the page or
/// linked; the answer is remembered as the default for the next time. Other files are only linked and are not asked
/// about.
@MainActor
enum AttachmentPicker {
    /// Whether the command can run: an editor with Markdown text is open and shown (not the preview alone).
    static func isAvailable(in session: VaultSession?, viewMode: ViewMode?) -> Bool {
        session?.canInsertAttachment == true && viewMode != .preview
    }

    /// Opens the file picker for the note at `path` (the open one).
    static func present(for path: String, in session: VaultSession) {
        guard session.canInsertAttachment, let note = session.openNote, note.path == path else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose the files to attach to the note")
        panel.begin { response in
            guard response == .OK, !panel.urls.isEmpty else { return }
            let urls = panel.urls
            Task { @MainActor in insert(urls, into: note, in: session) }
        }
    }

    private static func insert(_ urls: [URL], into note: OpenNote, in session: VaultSession) {
        let mode: AttachmentInsertMode
        switch AttachmentInsertPreference.current().decision(forFileNames: urls.map(\.lastPathComponent)) {
        case .use(let fixed):
            mode = fixed
        case .ask:
            guard let chosen = askMode() else { return }
            mode = chosen
            chosen.remember()
        }
        // Nothing is stored when the note was closed or locked while the panel was open.
        session.insertAttachments(urls.map { .file($0) }, into: note.path, mode: mode)
    }

    /// Asks how images and PDFs are inserted; the remembered choice is the default button. `nil` when cancelled.
    private static func askMode() -> AttachmentInsertMode? {
        let alert = NSAlert()
        alert.messageText = String(localized: "How should the files be inserted?")
        alert.informativeText = String(
            localized: "Images and PDFs can be shown in the page or linked. Other files are always linked.")
        let embed = String(localized: "Insert into page")
        let link = String(localized: "As link")
        let remembered = AttachmentInsertMode.remembered()
        for title in remembered == .embed ? [embed, link] : [link, embed] { alert.addButton(withTitle: title) }
        alert.addButton(withTitle: String(localized: "Cancel"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: return remembered
        case .alertSecondButtonReturn: return remembered == .embed ? .link : .embed
        default: return nil
        }
    }
}
