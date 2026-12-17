import AppKit
import PreviewKit
import SharedUI
import SwiftUI
import ThemeKit
import UniformTypeIdentifiers
import VaultKit

/// The themes of the note: what the surface of the note shows (export) and what goes on paper (print, always light).
struct NoteThemes: Sendable {
    var surface: ActiveTheme
    var printing: ActiveTheme
}

/// What the menus do with the open note of a window: export and print (docs/04).
struct NoteActions: Sendable {
    var exportHTML: @MainActor @Sendable () -> Void
    var exportPDF: @MainActor @Sendable () -> Void
    var printNote: @MainActor @Sendable () -> Void
    /// ⇧⌘C: the source of the selection of the preview goes to the pasteboard; false when the preview has none.
    var copyAsMarkdown: @MainActor @Sendable () -> Bool
}

extension FocusedValues {
    @Entry var noteActions: NoteActions?
}

extension EnvironmentValues {
    /// The export and print of the open note of this window, for the views of the window itself (the menu "…").
    @Entry var windowNoteActions: NoteActions?
}

/// Export of the open note to HTML and PDF and printing. All three render the note in a page of their own
/// (`PreviewExporter`), with the theme of the preview and the images of the vault, so they do not depend on
/// what the window shows.
@MainActor
enum NoteExport {
    enum Format {
        case html
        case pdf

        var contentType: UTType { self == .html ? .html : .pdf }
        var title: String {
            self == .html ? String(localized: "Export as HTML") : String(localized: "Export as PDF")
        }
    }

    /// A print operation that is still running (its page must live until the panel closes).
    private static var printing: [PrintSession] = []

    static func actions(session: VaultSession, host: PreviewHost, themes: NoteThemes) -> NoteActions? {
        // A locked note is exported only after it was unlocked for good (docs/16: no copy of plain text by accident).
        guard let open = session.openNote, open.diagram == nil, !LockedNoteName.isLocked(VaultPath.name(of: open.path))
        else { return nil }
        return NoteActions(
            exportHTML: { Task { await export(.html, session: session, host: host, theme: themes.surface) } },
            exportPDF: { Task { await export(.pdf, session: session, host: host, theme: themes.surface) } },
            printNote: { Task { await printNote(session: session, host: host, theme: themes.printing) } },
            copyAsMarkdown: { host.copySelectionAsMarkdown() })
    }

    /// Asks where to save and writes the file. The text is the one in the editor, with unsaved changes too.
    static func export(_ format: Format, session: VaultSession, host: PreviewHost, theme: ActiveTheme) async {
        guard let note = session.openNote else { return }
        let panel = NSSavePanel()
        panel.title = format.title
        panel.prompt = String(localized: "Export")
        panel.allowedContentTypes = [format.contentType]
        panel.nameFieldStringValue = fileName(for: note.path, extension: format == .html ? "html" : "pdf")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let exporter = host.makeExporter(session: session, note: note.path, text: note.text, theme: theme)
        else { return }
        do {
            try await write(format, of: note, to: url, using: exporter)
        } catch {
            fail(error)
        }
    }

    /// Renders the note in `exporter` and writes it to `url` (also what the debug argument `-N62Export` uses).
    static func write(_ format: Format, of note: OpenNote, to url: URL, using exporter: PreviewExporter) async throws {
        try await exporter.load(text: note.text, notePath: note.path)
        let title = noteTitle(note.path)
        switch format {
        case .html:
            let html = try await exporter.html(title: title)
            try Data(html.utf8).write(to: url, options: .atomic)
        case .pdf:
            try await exporter.writePDF(to: url, title: title)
        }
    }

    /// ⌘P: the print panel of the system. Paper is printed with the light appearance of the chosen theme.
    static func printNote(session: VaultSession, host: PreviewHost, theme: ActiveTheme) async {
        guard let note = session.openNote, let window = NSApp.keyWindow,
            let exporter = host.makeExporter(session: session, note: note.path, text: note.text, theme: theme)
        else { return }
        do {
            try await exporter.load(text: note.text, notePath: note.path)
        } catch {
            fail(error)
            return
        }
        let operation = exporter.printOperation(title: noteTitle(note.path))
        let printSession = PrintSession(exporter: exporter)
        printing.append(printSession)
        operation.runModal(
            for: window, delegate: printSession, didRun: #selector(PrintSession.didRun(_:success:contextInfo:)),
            contextInfo: nil)
    }

    fileprivate static func finished(_ session: PrintSession) {
        printing.removeAll { $0 === session }
    }

    private static func noteTitle(_ path: String) -> String {
        ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    private static func fileName(for path: String, extension: String) -> String {
        noteTitle(path) + "." + `extension`
    }

    private static func fail(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "The note could not be exported")
        alert.informativeText =
            (error as? PreviewExportError) == .printFailed
            ? String(localized: "The file could not be written.") : error.localizedDescription
        alert.addButton(withTitle: String(localized: "OK"))
        alert.runModal()
    }
}

/// Keeps the exporter alive while the print panel is open.
private final class PrintSession: NSObject, @unchecked Sendable {
    private let exporter: PreviewExporter

    @MainActor init(exporter: PreviewExporter) {
        self.exporter = exporter
    }

    @objc func didRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        Task { @MainActor in NoteExport.finished(self) }
    }
}
