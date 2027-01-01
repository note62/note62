import AppKit
import SharedUI
import SwiftUI

/// Receives the URLs the system hands to the app (docs/10): `note62://open?vault=…&note=…` from Calendar, Reminders
/// or another app. Only that host is acted on; everything else is ignored.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The windows of the app never merge into the tabs of macOS (the app has its own tabs): neither the tab bar nor
    /// "Merge All Windows" is offered, and a window opened by Finder does not join the one that is open (#801).
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        QuietStart.shared.prepare()
        // Readable pages of a journal whose export did not end with the app (docs/04).
        TemporaryExports().removeLeftovers()
    }

    func applicationWillTerminate(_ notification: Notification) { TemporaryExports().removeLeftovers() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NoteLinkOpener.shared.needsWindow = { Self.openMainWindowIfNoneComesUp() }
        NoteLinkOpener.shared.didHandle = { NSApp.activate(ignoringOtherApps: true) }
        NoteLinkOpener.shared.folderAccessRequest = { folder in
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.directoryURL = folder
            panel.message = String(
                localized: "Allow Note62 to read the folder of the note, so the files it links to are copied with it.")
            panel.prompt = String(localized: "Allow")
            return panel.runModal() == .OK ? panel.url : nil
        }
        QuietStart.shared.launched()
    }

    /// With the icon in the menu bar on, the app keeps running without windows (the icon stays); with it off, it quits.
    /// Started at login, it stays until a window was shown.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        QuietStart.shared.quitsAfterLastWindowClosed(iconEnabled: CaptureDesk.isIconEnabled())
    }

    /// Typed text that could not be written anywhere, neither to the note nor to a copy beside it (a full disk, a
    /// folder that is not writable, a note locked on another device while the vault has no key: no readable file may
    /// be written), is lost when the app quits: the user is asked first (docs/09, docs/16).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let reply = terminationReply()
        // The desk was written and closed for the quit: an open one is opened again when the user stays.
        if reply == .terminateCancel {
            NoteLinkOpener.shared.openModels.forEach { $0.quitWasCancelled() }
            MenuBarController.shared.quitWasCancelled()
        }
        return reply
    }

    private func terminationReply() -> NSApplication.TerminateReply {
        let names = NoteLinkOpener.shared.openModels.flatMap { $0.notesAtRiskOnQuit() }
        if !names.isEmpty {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Unsaved text would be lost")
            let list = ListFormatter.localizedString(byJoining: names)
            alert.informativeText = String(
                localized: """
                    The text of these notes could not be saved, not even as a copy beside the note: \(list). \
                    If you quit now, the text is discarded. Keep Note62 open and copy the text first, or remove what \
                    blocks saving (a full disk, a disconnected drive, missing permission, a locked vault).
                    """)
            alert.addButton(withTitle: String(localized: "Don't Quit"))
            alert.addButton(withTitle: String(localized: "Quit and Discard"))
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        // The menu bar window is written now (a text that cannot be written goes to a copy beside the note). Only
        // text that could be kept nowhere (the disk is full, the folder is not writable) is asked about.
        let deskNotes = MenuBarController.shared.flushDeskForQuit()
        if !deskNotes.isEmpty {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Text in the menu bar window would be lost")
            let list = ListFormatter.localizedString(byJoining: deskNotes)
            alert.informativeText = String(
                localized: """
                    The text of these notes could not be saved, not even as a copy beside the note: \(list). \
                    If you quit now, the text is discarded. Keep Note62 open and copy the text first.
                    """)
            alert.addButton(withTitle: String(localized: "Don't Quit"))
            alert.addButton(withTitle: String(localized: "Quit and Discard"))
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        return endConversionsThenTerminate()
    }

    /// A vault that is being converted to a new place is not left half way: the user is asked, the conversion is
    /// cancelled (it removes what it wrote to the new place) and the app ends only after that. A conversion that is
    /// switching the account cannot be cancelled and ends in a moment, so the app waits for it without asking.
    private func endConversionsThenTerminate() -> NSApplication.TerminateReply {
        guard SyncService.isAnyConversionRunning else { return .terminateNow }
        if SyncService.isAnyConversionCancellable {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "A conversion is running")
            alert.informativeText = String(
                localized: """
                    The vault is being converted to a new place. If you quit now, the conversion is cancelled and \
                    the app tries to remove what it wrote to the new place before it quits; something may remain, and \
                    the next start tells you. The old place and this Mac stay as they are, and you have to start the \
                    conversion again.
                    """)
            alert.addButton(withTitle: String(localized: "Don't Quit"))
            alert.addButton(withTitle: String(localized: "Quit and Cancel the Conversion"))
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        // Always: it also stops a new conversion from starting while the app waits.
        SyncService.cancelAllConversions()
        Task { @MainActor in
            await SyncService.waitForConversionsToEnd(seconds: 30)
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// A file or link arrived while the app ran without windows. When the system has not opened one in a moment, the
    /// main window scene is opened; at a cold start the window is already coming up and nothing is opened twice.
    /// `forIntent`: a shortcut that shows a note. The app may have been started in the background, where no window comes
    /// up at all and none has handed over the action that opens one: after a longer wait it is opened like from Finder.
    static func openMainWindowIfNoneComesUp(forIntent: Bool = false) {
        Task { @MainActor in
            let hadWindow = MenuBarController.shared.openMainWindow != nil
            try? await Task.sleep(for: .seconds(forIntent && !hadWindow ? 3 : 1))
            let hasWindow = NSApp.windows.contains {
                $0.isVisible && ($0.identifier?.rawValue.hasPrefix(WindowID.main) ?? false)
            }
            guard NoteLinkOpener.shared.openModels.isEmpty, !hasWindow else { return }
            // Nor has any after a start at login.
            if forIntent || QuietStart.shared.isQuiet {
                MenuBarController.shared.openMainWindowScene()
            } else {
                MenuBarController.shared.openMainWindow?()
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        NoteLinkOpener.shared.handle(urls)
    }
}

/// Reports the window to the opener of note links and shows the message of a link that opened nothing.
private struct NoteLinkModifier: ViewModifier {
    let model: AppModel
    @Environment(\.controlActiveState) private var controlActiveState
    @State private var themeImporter = ThemeImportModel()
    @Environment(AppearanceModel.self) private var appearance

    /// A file from Finder that could not be shown, or whose copy failed.
    private var shownFileFailure: ExternalFileFailure? { model.fileFailure ?? model.session?.externalFile?.copyFailure }

    private func clearFileFailure() {
        model.fileFailure = nil
        model.session?.externalFile?.copyFailure = nil
    }

    private func startNextTheme() {
        guard themeImporter.stage == nil, !model.pendingThemeFiles.isEmpty else { return }
        let file = model.pendingThemeFiles.removeFirst()
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        themeImporter.begin(file: file, appearance: appearance)
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: controlActiveState, initial: true) {
                if controlActiveState == .key { NoteLinkOpener.shared.markActive(model) }
            }
            .onDisappear { NoteLinkOpener.shared.unregister(model) }
            // A `.note62theme` from Finder is installed after a confirmation, one file at a time (docs/14).
            .themeImportDialogs(themeImporter)
            .onChange(of: model.pendingThemeFiles, initial: true) { startNextTheme() }
            .onChange(of: themeImporter.stage) { startNextTheme() }
            .alert(
                NoteLinkFailureText.title,
                isPresented: Binding(get: { model.linkFailure != nil }, set: { if !$0 { model.linkFailure = nil } }),
                presenting: model.linkFailure
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { failure in
                Text(NoteLinkFailureText.message(failure))
            }
            .alert(
                ExternalFileFailureText.title,
                isPresented: Binding(get: { shownFileFailure != nil }, set: { if !$0 { clearFileFailure() } }),
                presenting: shownFileFailure
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { failure in
                Text(ExternalFileFailureText.message(failure))
            }
    }
}

extension View {
    /// The window takes links `note62://open?…` (after it has restored its vault, see `RootView.start()`).
    func noteLinks(for model: AppModel) -> some View {
        modifier(NoteLinkModifier(model: model))
    }
}
