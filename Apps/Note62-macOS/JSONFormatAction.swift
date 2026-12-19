import AppKit
import SharedUI

/// Format JSON (#832): rewrites the open JSON file with an indent of two spaces. A file that is not valid JSON is not
/// changed; the error is shown.
@MainActor
enum JSONFormatAction {
    /// The command of the palette, enabled while a JSON file is open.
    static func paletteCommand(_ session: VaultSession) -> PaletteCommand {
        PaletteCommand(
            id: "formatJSON", title: String(localized: "Format JSON"), isEnabled: session.openNote?.canFormatJSON == true
        ) {
            run(session.openNote)
        }
    }

    static func run(_ note: OpenNote?) {
        guard let note, let error = note.formatJSON() else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = String(localized: "The JSON could not be formatted")
        alert.informativeText = String(localized: "Error on line \(error.line): \(error.message)")
        alert.addButton(withTitle: String(localized: "OK"))
        alert.runModal()
    }
}
