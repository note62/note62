import AppKit
import PreviewKit
import SharedUI
import SwiftUI
import ThemeKit

/// The themes of the note: what the surface of the note shows (export) and what goes on paper (print, always light).
struct NoteThemes: Sendable {
    var surface: ActiveTheme
    var printing: ActiveTheme
}

/// What the menus do with the open note of a window: export and print (docs/04).
struct NoteActions: Sendable {
    var exportHTML: @MainActor @Sendable () -> Void
    var exportPDF: @MainActor @Sendable () -> Void
    var exportDOCX: @MainActor @Sendable () -> Void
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

extension NoteExportFormat {
    var title: String {
        switch self {
        case .html: String(localized: "Export as HTML")
        case .pdf: String(localized: "Export as PDF")
        case .docx: String(localized: "Export as Word")
        }
    }
}

/// Export of the open note to HTML, PDF and Word (DOCX) and printing. All render the note in a page of their own
/// (`PreviewExporter`), with the theme of the preview and the images of the vault, so they do not depend on
/// what the window shows. A Word document is white paper, so it takes the light theme of printing.
@MainActor
enum NoteExport {
    typealias Format = NoteExportFormat

    /// The command of the palette that exports to Word (the one of the menus, here for the palette).
    static func wordCommand(_ note: NoteActions?) -> PaletteCommand {
        PaletteCommand(id: "exportDOCX", title: String(localized: "Export as Word…"), isEnabled: note != nil) {
            note?.exportDOCX()
        }
    }

    /// A print operation that is still running (its page must live until the panel closes).
    private static var printing: [PrintSession] = []

    static func actions(session: VaultSession, host: PreviewHost, themes: NoteThemes) -> NoteActions? {
        // A locked note is exported only after it was unlocked for good (docs/16: no copy of plain text by accident).
        guard session.exportableNote != nil else { return nil }
        return NoteActions(
            exportHTML: { Task { await export(.html, session: session, host: host, theme: themes.surface) } },
            exportPDF: { Task { await export(.pdf, session: session, host: host, theme: themes.surface) } },
            exportDOCX: { Task { await export(.docx, session: session, host: host, theme: themes.printing) } },
            printNote: { Task { await printNote(session: session, host: host, theme: themes.printing) } },
            copyAsMarkdown: { host.copySelectionAsMarkdown() })
    }

    /// Asks where to save and writes the file. The text is the one in the editor, with unsaved changes too.
    static func export(_ format: Format, session: VaultSession, host: PreviewHost, theme: ActiveTheme) async {
        guard let note = session.exportableNote else { return }
        let panel = NSSavePanel()
        panel.title = format.title
        panel.prompt = String(localized: "Export")
        panel.allowedContentTypes = [format.contentType]
        panel.nameFieldStringValue = format.fileName(for: note.path)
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
        try await format.write(of: note, to: url, using: exporter)
    }

    /// ⌘P: the print panel of the system. Paper is printed with the light appearance of the chosen theme.
    static func printNote(session: VaultSession, host: PreviewHost, theme: ActiveTheme) async {
        guard let note = session.exportableNote, let window = NSApp.keyWindow,
            let exporter = host.makeExporter(session: session, note: note.path, text: note.text, theme: theme)
        else { return }
        do {
            try await exporter.loadForPrinting(text: note.text, notePath: note.path)
        } catch {
            fail(error)
            return
        }
        let title = Format.noteTitle(note.path)
        run(exporter.printOperation(title: title), title: title, keeping: exporter, in: window)
    }

    /// Shows the print panel of `operation`; `owner` (what is printed) lives until the panel closes.
    static func run(_ operation: NSPrintOperation, title: String, keeping owner: AnyObject, in window: NSWindow) {
        operation.jobTitle = title
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        let printSession = PrintSession(owner: owner)
        printing.append(printSession)
        operation.runModal(
            for: window, delegate: printSession, didRun: #selector(PrintSession.didRun(_:success:contextInfo:)),
            contextInfo: nil)
    }

    fileprivate static func finished(_ session: PrintSession) {
        printing.removeAll { $0 === session }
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

/// Keeps what is printed (an exporter, a document, a view) alive while the print panel is open.
private final class PrintSession: NSObject, @unchecked Sendable {
    private let owner: AnyObject

    @MainActor init(owner: AnyObject) {
        self.owner = owner
    }

    @objc func didRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        Task { @MainActor in NoteExport.finished(self) }
    }
}
