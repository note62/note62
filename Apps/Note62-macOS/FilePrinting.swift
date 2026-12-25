import AppKit
import LockKit
import PDFKit
import PreviewKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// ⌘P of a window: the open note, or the file it shows.
struct PrintCommand: Sendable {
    var run: @MainActor @Sendable () -> Void
}

/// Prints a file of the vault, for the menus of the views of a window.
struct PrintFileAction: Sendable {
    var run: @MainActor @Sendable (String) -> Void
}

extension FocusedValues {
    @Entry var printCommand: PrintCommand?
}

extension EnvironmentValues {
    @Entry var printFile: PrintFileAction?
}

/// "Print…" in the menu of a file: only for a file that can be printed, disabled while a protected one is locked.
struct PrintFileButton: View {
    let session: VaultSession
    let path: String
    @Environment(\.printFile) private var printFile

    var body: some View {
        if PrintableFile(path: path) != nil {
            Button("Print…") { printFile?.run(path) }
                .disabled(!session.canPrintFile(path))
        }
    }
}

/// ⌘P and "Print…" of the files for the views of a window.
struct FilePrintSupport: ViewModifier {
    let session: VaultSession
    let host: PreviewHost
    let themes: NoteThemes

    func body(content: Content) -> some View {
        content
            .focusedSceneValue(\.printCommand, FilePrinting.command(session: session, host: host, themes: themes))
            .environment(\.printFile, FilePrinting.action(session: session, host: host, themes: themes))
    }
}

/// "Print…" of a file of the vault on the Mac (#1098, docs/04): a PDF, an image or a diagram file, printed with the
/// print panel of the system. A protected one is asked about first (docs/16).
@MainActor
enum FilePrinting {
    /// Paper is printed with the light appearance of the chosen theme.
    static func action(session: VaultSession, host: PreviewHost, themes: NoteThemes) -> PrintFileAction {
        PrintFileAction { path in Task { await print(path, session: session, host: host, theme: themes.printing) } }
    }

    /// The open note when the window shows it, otherwise the file it shows; `nil` disables the command.
    static func command(session: VaultSession, host: PreviewHost, themes: NoteThemes) -> PrintCommand? {
        if let note = NoteExport.actions(session: session, host: host, themes: themes) {
            return PrintCommand(run: note.printNote)
        }
        guard let path = session.shownPrintablePath else { return nil }
        let file = action(session: session, host: host, themes: themes)
        return PrintCommand { file.run(path) }
    }

    static func paletteCommand(_ command: PrintCommand?) -> PaletteCommand {
        PaletteCommand(id: "print", title: String(localized: "Print…"), shortcut: "⌘P", isEnabled: command != nil) {
            command?.run()
        }
    }

    static func print(_ path: String, session: VaultSession, host: PreviewHost, theme: ActiveTheme) async {
        // The window is taken before any alert becomes the key one.
        guard session.canPrintFile(path), let window = NSApp.keyWindow else { return }
        if session.printNeedsConfirmation(path), !confirmed() { return }
        let title = LockedAttachment.plainName(of: VaultPath.name(of: path)) ?? VaultPath.name(of: path)
        switch await session.printableContent(at: path) {
        case .content(.pdf(let data)):
            guard let document = PDFDocument(data: data),
                let operation = document.printOperation(
                    for: printInfo(), scalingMode: .pageScaleDownToFit, autoRotate: true)
            else { return fail(String(localized: "This file cannot be printed.")) }
            NoteExport.run(operation, title: title, keeping: document, in: window)
        case .content(.image(let data)):
            guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else {
                return fail(String(localized: "This file cannot be printed."))
            }
            let info = printInfo()
            info.orientation = image.size.width > image.size.height ? .landscape : .portrait
            info.horizontalPagination = .fit
            info.verticalPagination = .fit
            info.isHorizontallyCentered = true
            info.isVerticallyCentered = true
            let view = NSImageView(frame: NSRect(origin: .zero, size: image.size))
            view.imageScaling = .scaleProportionallyUpOrDown
            view.image = image
            NoteExport.run(NSPrintOperation(view: view, printInfo: info), title: title, keeping: view, in: window)
        case .content(.page(let markdown, let notePath)):
            guard let exporter = host.makeExporter(session: session, note: notePath, text: markdown, theme: theme)
            else { return fail(String(localized: "This file cannot be printed.")) }
            do {
                try await exporter.loadForPrinting(text: markdown, notePath: notePath)
            } catch {
                return fail(error.localizedDescription)
            }
            NoteExport.run(exporter.printOperation(title: title), title: title, keeping: exporter, in: window)
        case .locked:
            fail(String(localized: "Unlock the notes to print this file."))
        case .passwordProtected:
            fail(String(localized: "A PDF with a password cannot be printed from Note62. Open it in another app."))
        case .failed:
            fail(String(localized: "The file could not be read."))
        }
    }

    private static func printInfo() -> NSPrintInfo {
        NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo()
    }

    private static func confirmed() -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Print a protected file?")
        alert.informativeText = String(localized: "The printed copy is not protected.")
        alert.addButton(withTitle: String(localized: "Print"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func fail(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "The file could not be printed")
        alert.informativeText = message
        alert.addButton(withTitle: String(localized: "OK"))
        alert.runModal()
    }
}
