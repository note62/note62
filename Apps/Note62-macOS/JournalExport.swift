import AppKit
import PreviewKit
import SharedUI
import SwiftUI

/// "Export as PDF…" of the menu File while the window shows the page of a journal.
struct ShownJournalExport: Sendable {
    var run: @MainActor @Sendable () -> Void
}

extension FocusedValues {
    @Entry var shownJournalExport: ShownJournalExport?
}

/// The export of a journal as PDF on the Mac (ADR 0015, J9): the question about a protected one and the save panel.
@MainActor
enum JournalExport {
    static func action(
        _ model: JournalExportModel, session: VaultSession, host: PreviewHost, themes: NoteThemes
    ) -> EnvironmentAction<String> {
        EnvironmentAction { path in
            Task { await export(path, model: model, session: session, host: host, theme: themes.surface) }
        }
    }

    /// For the journal whose page the window shows; `nil` disables the command.
    static func command(
        _ model: JournalExportModel, session: VaultSession, host: PreviewHost, themes: NoteThemes
    ) -> ShownJournalExport? {
        guard !model.isBusy, let path = session.shownJournalPath, session.canExportJournal(path) else { return nil }
        return ShownJournalExport {
            Task { await export(path, model: model, session: session, host: host, theme: themes.surface) }
        }
    }

    private static func export(
        _ path: String, model: JournalExportModel, session: VaultSession, host: PreviewHost, theme: ActiveTheme
    ) async {
        guard !model.isBusy, session.canExportJournal(path) else { return }
        let isProtected = session.journalExportNeedsConfirmation(path)
        if isProtected, !confirmed() { return }
        let panel = NSSavePanel()
        panel.title = NoteExportFormat.pdf.title
        panel.prompt = String(localized: "Export")
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = JournalExportModel.fileName(of: path)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let request = JournalExportRequest(journal: path, theme: theme, confirmed: isProtected)
        _ = await model.export(request, of: session, host: host, to: url)
    }

    private static func confirmed() -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Export a protected journal?")
        alert.informativeText = String(
            localized:
                "The PDF is not encrypted. Everybody who gets the file can read the entries and see their photos.")
        alert.addButton(withTitle: String(localized: "Export"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// The export of journals for the views and the menus of a window.
struct JournalExportSupport: ViewModifier {
    let model: JournalExportModel
    let session: VaultSession
    let host: PreviewHost
    let themes: NoteThemes

    func body(content: Content) -> some View {
        content
            .focusedSceneValue(
                \.shownJournalExport, JournalExport.command(model, session: session, host: host, themes: themes)
            )
            .environment(\.exportJournal, JournalExport.action(model, session: session, host: host, themes: themes))
            .journalExportState(model)
    }
}
