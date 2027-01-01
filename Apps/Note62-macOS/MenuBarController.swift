import AppKit
import EditorKit
import SharedUI
import SwiftUI
import VaultKit

/// The icon of the app in the menu bar (docs/09, "Ikona v menubaru"): a click, left or right, opens the window under
/// it. The rules are in `CaptureDesk` and `MenuWindow`; this wires them to the status item, the panel and the windows.
@MainActor
final class MenuBarController: NSObject {
    static let shared = MenuBarController()

    /// The setting of the removed "Vault" submenu: deleted at the start, nothing reads it any more.
    private static let removedVaultKey = "menuBarVaultID"

    private var item: NSStatusItem?
    /// The window AppKit keeps for the status item; its appearance is the one of the menu bar (#1283).
    var statusWindow: NSWindow? { item?.button?.window }
    /// The badge with the number of tasks over the icon (#930); the rules and the drawing are `MenuBarTaskBadge`.
    private var badge: MenuBarTaskBadge?
    private var appearance: AppearanceModel?
    /// Opens the Settings scene (`@Environment(\.openSettings)` of a window, see `OpenSettingsHandoff`).
    var openSettings: (@MainActor () -> Void)?
    /// Opens the main window scene (`@Environment(\.openWindow)`, handed over like `openSettings`).
    var openMainWindow: (@MainActor () -> Void)?
    /// The window of the desk. A non-activating panel: it takes the keyboard without activating the app, so the main
    /// windows of the app stay where they are (activating the app would bring all of them forward).
    private var panel: DeskPanel?
    /// Closes the desk on a click outside of it (in another app, or in a window of this one).
    private var clickMonitors: [Any] = []
    /// The press that closed the desk, until the click it belongs to is handled.
    private var closingPress: CaptureDesk.Press?
    private let deskModel = CaptureDeskModel()
    /// What the window shows, apart from the note (`deskModel`).
    private let windowState = MenuWindowState()
    /// The vault that is open while no window shows it: for the desk, the MCP server, the start at login
    /// and after the last window closed.
    let windowless = WindowlessVault { RootView.makeModel() }
    private var standalone: AppModel? { windowless.model }
    /// How many times a window opened a vault.
    private var windowOpenings = 0
    private var observer: NSObjectProtocol?
    /// Takes the links the Share extension leaves in the shared container (docs/10); none without an App Group.
    private var shareClips: ShareClipIntake?

    /// Starts following the setting; a repeated call does nothing.
    func start(appearance: AppearanceModel) {
        guard self.appearance == nil else { return }
        self.appearance = appearance
        UserDefaults.standard.removeObject(forKey: Self.removedVaultKey)
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.apply() }
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                _ = self?.deskModel.flushForQuit()
                self?.windowless.close()
            }
        }
        // Daily notes can be turned on or off, or another vault brought forward: looked at again when the window
        // changes and when the app is left, which is before a global shortcut is used from another app.
        for name in [NSWindow.didBecomeKeyNotification, NSApplication.didResignActiveNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.applyShortcuts() }
            }
        }
        apply()
        startShareClips()
    }

    /// Writes the shared links into the vault of the desk (the vault of the quick note, else the last one used), at
    /// the start and whenever the extension leaves another one.
    private func startShareClips() {
        guard shareClips == nil, let mailbox = ShareClipMailbox.shared() else { return }
        let intake = ShareClipIntake(
            mailbox: mailbox,
            writer: { [weak self] in await self?.deskSession(quietly: QuietStart.shared.isQuiet) })
        shareClips = intake
        intake.start()
    }

    private func apply() {
        // The session of the desk without a window follows the search settings like a window does (#907).
        standalone?.setEnrichment(SearchSettings.enrichment)
        standalone?.setReadsAttachments(SearchSettings.readsAttachments)
        BackgroundServices.shared.settingsDidChange()
        applyShortcuts()
        if CaptureDesk.isIconEnabled() {
            // The mark chosen in the appearance settings (#927); its change is saved to the defaults, so it lands here.
            let image = MenuBarIcon.image(appearance?.settings.menuBarIcon ?? .squareCircle)
            if let item {
                if item.button?.image !== image { item.button?.image = image }
                showBadge()
                return
            }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = image
            item.button?.target = self
            item.button?.action = #selector(clicked)
            item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
            self.item = item
            showBadge()
        } else if let item {
            closeDesk()
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
        }
    }

    /// The shortcuts need the icon (the desk opens under it); a change of the settings counts at once.
    private func applyShortcuts() {
        GlobalShortcut.shared.onPress = { [weak self] in self?.pressed($0) }
        // Unlike `dailyNotesAvailable` this changes nothing (no session is dropped): it runs very often.
        let window = NoteLinkOpener.shared.activeModel?.session
        let dailyNotes = (window ?? standalone?.session)?.dailyNotesEnabled ?? true
        GlobalShortcut.shared.apply(CaptureDesk.globalShortcuts(dailyNotesEnabled: dailyNotes))
    }

    /// Shows the badge of the tasks over the icon (`nil` hides it); called when the counts or the badge switch change.
    func setBadge(_ badge: MenuBarTaskBadge?) {
        guard badge != self.badge else { return }
        self.badge = badge
        showBadge()
    }

    private func showBadge() {
        guard let item, let button = item.button else { return }
        // Wider only while a badge is shown, so that the badge has room beside the icon (#1699).
        let length =
            badge == nil
            ? NSStatusItem.squareLength
            : MenuBarTaskBadge.itemLength(icon: MenuBarIcon.size, thickness: NSStatusBar.system.thickness)
        if item.length != length { item.length = length }
        // The overlay is in the button only while a badge is shown (#1069).
        MenuBarIconOverlayView.show(badge, icon: MenuBarIcon.size, in: button)
        button.setAccessibilityValue(badge?.label)
    }

    @objc private func clicked() {
        let press = closingPress
        closingPress = nil
        if !CaptureDesk.closedByThisClick(press, count: Self.pressCount(), iconFrame: iconFrame()) {
            toggle(.click)
        }
    }

    // MARK: Window

    private func toggle(_ trigger: MenuWindow.Trigger) {
        if panel != nil { closeDesk() } else { show(trigger) }
    }

    private func show(_ trigger: MenuWindow.Trigger) {
        guard let button = item?.button, let appearance else { return }
        deskModel.onNoteShown = { [weak self] in self?.takeKeyboard() }
        // The previous target goes at once: the vault may take a moment to open, and Return must not write to the old one.
        deskModel.close()
        let layout = MenuWindow.layout(for: trigger, enabled: MenuWindow.enabledParts())
        deskModel.takesFocus = layout.focus == .note
        windowState.layout = layout
        windowState.search = nil
        windowState.session = deskSessionNow()
        windowState.taskFocusRequest = layout.focus == .newTask ? 0 : nil
        windowState.maxHeight = (button.window?.screen?.visibleFrame.height).map { $0 - 8 } ?? 800
        let host = NSHostingController(rootView: AnyView(EmptyView()))
        // The panel is placed and sized here, not by the content.
        host.sizingOptions = []
        let panel = DeskPanel(contentViewController: host)
        host.rootView = AnyView(windowView(in: panel).environment(appearance))
        panel.place(under: button, size: CGSize(width: CaptureDesk.windowWidth, height: 400))
        self.panel = panel
        panel.orderFrontRegardless()
        // Only this window is key; the app is not activated, so no other window of the app comes forward.
        takeKeyboard()
        watchClicksOutside()
        Task {
            let session = await deskSession()
            // Closed or replaced while the vault opened.
            guard panel === self.panel else { return }
            windowState.session = session
            await loadDesk(from: session)
        }
    }

    /// The note of the window, or only its vault when the note is not shown (a new task still needs it).
    private func loadDesk(from session: VaultSession?) async {
        guard windowState.layout.parts.contains(.note) else { return deskModel.attach(session) }
        await deskModel.load(from: session, target: CaptureDesk.storedTarget())
    }

    /// Closes the panel that made a view, not the one that is open by the time an action finishes.
    private func closer(of panel: DeskPanel) -> () -> Void {
        { [weak self, weak panel] in
            if let self, let panel, panel === self.panel { self.closeDesk() }
        }
    }

    private func windowView(in panel: DeskPanel) -> some View {
        let actions = MenuWindowActions(
            newNote: { [weak self] in
                self?.closeDesk()
                self?.newNote()
            },
            openApp: { [weak self] in
                self?.closeDesk()
                self?.showApp()
            },
            openSettings: { [weak self] in
                self?.closeDesk()
                self?.showSettings()
            },
            openFile: { [weak self] path in
                guard let self, let session = windowState.session else { return }
                closeDesk()
                openInDeskVault(path, in: session)
            },
            openNoteInApp: { [weak self] in self?.openCaptureInApp() },
            openTaskNote: { [weak self] path, session in self?.openInDeskVault(path, in: session) },
            openTask: { [weak self] row, session in
                self?.closeDesk()
                self?.inWindow(of: session) { $0.open(row.notePath, line: .disk(DiskLine(row.line))) }
            },
            showTodayTasks: { [weak self] session in
                self?.closeDesk()
                self?.inWindow(of: session) { $0.showTaskView(.today) }
            },
            showList: { [weak self] section, session in
                self?.closeDesk()
                self?.inWindow(of: session) { $0.requestedListSection = section }
            },
            close: closer(of: panel))
        return MenuWindowView(state: windowState, desk: deskModel, actions: actions)
            // The panel is as high as the content.
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { [weak panel, windowState] height in
                windowState.contentHeight = height
                panel?.fit(height: height)
            }
            .frame(maxHeight: .infinity, alignment: .top)
    }

    /// Makes the window of the open desk the key window, so the editor in it (the first responder) can be typed into.
    private func takeKeyboard() {
        panel?.makeKeyAndOrderFront(nil)
    }

    /// Closes the desk: what is typed is written, the clicks are no longer watched, the panel goes.
    private func closeDesk() {
        for monitor in clickMonitors { NSEvent.removeMonitor(monitor) }
        clickMonitors = []
        guard let panel else { return }
        self.panel = nil
        panel.orderOut(nil)
        deskModel.close()
        retireStandalone(ifOpenInWindow: standalone?.session?.vault.id)
    }

    /// A click outside of the desk closes it, as it did as a popover. Windows that belong to the desk (the picker of
    /// the Share button) are not outside: only a click in a document window of the app, or in another app.
    private func watchClicksOutside() {
        let mouse: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let outside: (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.closeDeskOnPress() }
        }
        let inside: (NSEvent) -> NSEvent? = { [weak self] event in
            MainActor.assumeIsolated {
                if let self, let window = event.window, window !== self.panel, window.styleMask.contains(.titled) {
                    self.closeDeskOnPress()
                }
            }
            return event
        }
        let global = NSEvent.addGlobalMonitorForEvents(matching: mouse, handler: outside)
        let local = NSEvent.addLocalMonitorForEvents(matching: mouse, handler: inside)
        clickMonitors = [global, local].compactMap { $0 }
    }

    private func pressed(_ action: CaptureDesk.GlobalAction) {
        switch action {
        // An open window only moves the caret into the field; the quick note closes it when the caret is there.
        case .quickNote: perform(.quickNoteShortcut, caretIsInNote: caretIsInNote)
        case .newTask: openWindow(focus: .newTask)
        // The window would stay over the note that opens.
        case .newNote:
            closeDesk()
            newNote()
        case .today:
            closeDesk()
            openToday()
        case .search:
            openWindow(focus: .search)
        }
    }

    /// Writes the desk before the app quits; the names of the notes whose text could be kept nowhere.
    func flushDeskForQuit() -> [String] { deskModel.flushForQuit() }

    /// The user did not quit after all: an open desk, which the flush closed, shows its note again.
    func quitWasCancelled() {
        guard panel != nil else { return }
        deskModel.takesFocus = false
        Task { await loadDesk(from: await deskSession()) }
    }

    private func openCaptureInApp() {
        let session = deskSessionNow()
        let target = CaptureDesk.storedTarget()
        // The note the desk shows: after midnight today's note is another one than the text typed here.
        // The text typed goes to the file first: the window reads the file, and a new note is not there before.
        let shown = deskModel.finishForOpening()
        closeDesk()
        guard let session else { return }
        Task {
            var path = shown
            // Without a shown note (the desk was not ready) only a resolvable target is opened, never another note.
            if path == nil { path = try? await session.deskNotePath(for: target) }
            if let path { openInDeskVault(path, in: session) }
        }
    }

    /// Whether the vault of the desk has daily notes on (the setting of the target is shown only then); without a
    /// vault open it stays available.
    var dailyNotesAvailable: Bool { deskSessionNow()?.dailyNotesEnabled ?? true }

    /// Shows `path` of the desk's vault in a window: the one that has the vault open, else the link opener opens the
    /// vault (as a `note62://` link does).
    private func openInDeskVault(_ path: String, in session: VaultSession, asNewNote: Bool = false) {
        inWindow(of: session) { await $0.openAfterRefresh(path, asNewNote: asNewNote) }
    }

    /// Runs `body` with the session of a window of the vault of `session`, opening the vault when no window has it.
    private func inWindow(of session: VaultSession, _ body: @escaping @MainActor (VaultSession) async -> Void) {
        showApp()
        let id = session.vault.id
        let models = NoteLinkOpener.shared.openModels
        let sessions = models.map(\.session)
        // The window the user works in, when it has the vault: the note must not go to another window of it.
        let active = NoteLinkOpener.shared.activeModel.flatMap { active in models.firstIndex { $0 === active } }
        let index = CaptureDesk.windowIndex(forVault: id, among: sessions.map { $0?.vault.id }, activeWindow: active)
        let (activeText, chosenText) = (active.map(String.init) ?? "none", index.map(String.init) ?? "none")
        CaptureDesk.log.info(
            """
            open in window: windows \(models.count, privacy: .public), active \(activeText, privacy: .public), \
            chosen \(chosenText, privacy: .public)
            """)
        if let index, let window = sessions[index] {
            Task { await body(window) }
            return
        }
        // No window has the vault: a window opens it by its ID (a link names it, and names are not unique).
        guard let recent = (NoteLinkOpener.shared.activeModel ?? standalone)?.recents.first(where: { $0.id == id })
        else {
            CaptureDesk.log.error("open in window: no window has the vault and it is not in the recent vaults")
            return
        }
        Task {
            for _ in 0..<50 {
                if let model = NoteLinkOpener.shared.activeModel ?? NoteLinkOpener.shared.openModels.first {
                    // Not again when the window took the vault over from the desk.
                    if model.session?.vault.id != id { await model.open(recent: recent) }
                    if let window = model.session, window.vault.id == id { await body(window) }
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    // MARK: Vault

    /// The session of the window the user works in, else the one of the icon (the vault used last).
    private func deskSessionNow() -> VaultSession? {
        dropStaleStandalone()
        let models = NoteLinkOpener.shared.openModels
        let source = CaptureDesk.deskSource(
            windowVaults: models.map { $0.session?.vault.id },
            activeWindow: NoteLinkOpener.shared.activeModel.flatMap { active in models.firstIndex { $0 === active } },
            standaloneVault: standalone?.session?.vault.id)
        switch source {
        case .window(let index): return models[index].session
        case .standalone: return standalone?.session
        case .none: return nil
        }
    }

    /// The session the icon opened itself is dropped when another vault was opened last since: it would keep taking
    /// the text of the desk (and synchronizing it) into the old vault, and the last one could not be restored.
    private func dropStaleStandalone() {
        guard let standalone,
            CaptureDesk.isStale(standaloneVault: standalone.session?.vault.id, lastVault: standalone.lastVaultID)
        else { return }
        CaptureDesk.log.info("standalone session dropped: another vault was opened last")
        windowless.close()
    }

    /// A window that has the vault of the standalone session open takes over (its session synchronizes): the
    /// standalone one stops, so the vault is never synchronized twice.
    private func retireStandalone(ifOpenInWindow id: UUID?) {
        guard let standalone, let id, standalone.session?.vault.id == id,
            NoteLinkOpener.shared.openModels.contains(where: { $0 !== standalone && $0.session?.vault.id == id })
        else { return }
        windowless.close()
    }

    /// The session the desk writes to; without a window the vault is opened by the icon itself.
    private func deskSession(quietly: Bool = false) async -> VaultSession? {
        retireStandalone(ifOpenInWindow: standalone?.session?.vault.id)
        if let session = deskSessionNow() { return session }
        return await windowless.open(quietly: quietly)
    }

    /// The vault opened last, for the MCP server while no window is open (docs/08); the desk uses the same session.
    /// `nil` while a window is open, also one without a vault, and without the icon (the app then ends with its windows,
    /// unless it was started at login and has shown none yet).
    func modelWithoutWindow() async -> AppModel? {
        // A window that is closing stopped its session or left it here, whether or not it is off the list already.
        let isWindowOpen = NoteLinkOpener.shared.openModels.contains {
            $0 !== standalone && $0.session?.isStopped != true
        }
        let isQuiet = QuietStart.shared.isQuiet
        guard !isWindowOpen, isQuiet || CaptureDesk.isIconEnabled() else { return nil }
        let openings = windowOpenings
        let session = await deskSession(quietly: isQuiet)
        // A window came up with a vault while this one was opening.
        if openings != windowOpenings { retireStandalone() }
        return session != nil && standalone?.session === session ? standalone : nil
    }

    /// The last window closes: its vault stays open here while the app goes on with the icon (`WindowlessVault.keep`).
    func keep(_ model: AppModel, isLastWindow: Bool) -> Bool {
        let quits = QuietStart.shared.quitsAfterLastWindowClosed(iconEnabled: CaptureDesk.isIconEnabled())
        // An open desk may still write to a session of its own, which ends now.
        if isLastWindow, !quits, let standalone, standalone !== model { closeDesk() }
        return windowless.keep(model, isLastWindow: isLastWindow, appKeepsRunning: !quits)
    }

    /// A window opened the vault `id`: the session without a window ends (the same vault must not be synchronized twice,
    /// another one was opened last since). An open desk keeps it until it closes.
    func windowDidOpen(_ id: UUID?) {
        guard id != nil else { return }
        windowOpenings += 1
        retireStandalone()
    }

    private func retireStandalone() {
        guard panel == nil, standalone?.session != nil else { return }
        windowless.close()
    }

    /// A model that never gets a window, for the App Intents.
    static func makeWindowless() -> AppModel {
        AppModel(
            store: UserDefaultsVaultStore(), welcomeNote: { WelcomeNote.localized() }, indexLocation: .standard,
            enrichment: SearchSettings.enrichment, readsAttachments: SearchSettings.readsAttachments,
            recentsStore: UserDefaultsNoteRecentsStore(),
            trashSweepStore: UserDefaultsTrashSweepStore(), gitSyncNoticeStore: UserDefaultsGitSyncNoticeStore(),
            lockServices: .app, syncServices: RootView.syncServices,
            applicationSupport: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
            agentTokens: .live)
    }

    // MARK: Actions

    private func newNote() {
        // The note asked for must not stay behind the Settings window.
        SettingsWindowSizing.closeUnlessSheetOpen()
        Task {
            guard let session = await deskSession(),
                let path = await session.createNote(
                    named: String(localized: "Untitled"), in: session.captureFolder, opening: false)
            else { return }
            openInDeskVault(path, in: session, asNewNote: true)
        }
    }

    private func openToday() {
        SettingsWindowSizing.closeUnlessSheetOpen()
        Task {
            guard let session = await deskSession(), let path = await session.openDailyNote(reveal: false)
            else { return }
            openInDeskVault(path, in: session)
        }
    }

    private func showSettings() {
        showApp(window: false)
        // The supported way is the `openSettings` action of SwiftUI, handed over by a window of the app. Without a
        // window so far (a start at login) the item of the app menu (⌘,) does the same; the responder action of the
        // system is only the last fallback.
        let items = NSApp.mainMenu?.items.first?.submenu?.items ?? []
        if let openSettings {
            openSettings()
        } else if let item = items.first(where: { $0.keyEquivalent == "," }), let action = item.action {
            NSApp.sendAction(action, to: item.target, from: item)
        } else {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
    }

    // MARK: Windows

    /// Brings the app forward. Without a window of the editor (the Licenses or About window is none) the main window
    /// scene is opened.
    private func showApp(window: Bool = true) {
        NSApp.activate(ignoringOtherApps: true)
        guard window, NoteLinkOpener.shared.openModels.isEmpty else { return }
        openMainWindowScene()
    }

    /// Opens the main window scene. Without a window so far there is no action of SwiftUI for it: the app is then opened
    /// like from Finder.
    func openMainWindowScene() {
        if let openMainWindow {
            openMainWindow()
        } else {
            NSWorkspace.shared.open(Bundle.main.bundleURL)
        }
    }
}

// MARK: - The window of the icon

extension MenuBarController {
    /// Opens the window under the icon with the caret where asked; an open window only moves the caret.
    func openWindow(focus: MenuWindow.Focus) {
        let trigger: MenuWindow.Trigger =
            switch focus {
            case .note: .quickNoteShortcut
            case .search: .searchShortcut
            case .newTask: .newTaskShortcut
            }
        perform(trigger, caretIsInNote: false)
    }

    private func perform(_ trigger: MenuWindow.Trigger, caretIsInNote: Bool) {
        let open = panel == nil ? nil : windowState.layout
        switch MenuWindow.step(for: trigger, open: open, caretIsInNote: caretIsInNote) {
        case .show: show(trigger)
        case .close: closeDesk()
        case .replace:
            closeDesk()
            show(trigger)
        case .moveCaret(let focus): moveCaret(to: focus)
        }
    }

    /// Whether the caret is in the note, or on its way there, or the note part has no editor to take it.
    private var caretIsInNote: Bool {
        switch deskModel.state {
        case .noVault, .locked, .failed: return true
        case .loading: return windowState.layout.focus == .note && deskModel.takesFocus
        case .ready:
            // The fields of the window edit with a field editor; only the note is a text view of its own.
            guard let text = panel?.firstResponder as? NSTextView else { return false }
            return !text.isFieldEditor
        }
    }

    private func moveCaret(to focus: MenuWindow.Focus) {
        takeKeyboard()
        deskModel.takesFocus = focus == .note
        windowState.layout.focus = focus
        switch focus {
        case .search: windowState.searchFocusRequest += 1
        case .note:
            // The results stand over the note and the tasks: they give way first.
            windowState.search?.query = ""
            deskModel.focusNote()
        case .newTask:
            windowState.search?.query = ""
            windowState.taskFocusRequest = (windowState.taskFocusRequest ?? 0) + 1
        }
    }
}

// MARK: - The click that closed the desk

extension MenuBarController {
    /// The presses of both buttons that act on the icon, as the system counts them.
    private static func pressCount() -> UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
            &+ CGEventSource.counterForEventType(.combinedSessionState, eventType: .rightMouseDown)
    }

    private func iconFrame() -> CGRect? {
        guard let button = item?.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func closeDeskOnPress() {
        closingPress = CaptureDesk.Press(location: NSEvent.mouseLocation, count: Self.pressCount())
        closeDesk()
    }
}
