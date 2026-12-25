import AppKit
import SharedUI
import SwiftUI
import VaultKit

/// The icon of the app in the menu bar (docs/09, "Ikona v menubaru"): a left click opens the capture desk, a right
/// click the menu. The rules are in `CaptureDesk`; this wires them to the status item, the panel and the windows.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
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
    /// The vault of the desk when no window has it open (the app runs without windows).
    private var standalone: AppModel?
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
            MainActor.assumeIsolated { _ = self?.deskModel.flushForQuit() }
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
        let intake = ShareClipIntake(mailbox: mailbox, writer: { [weak self] in await self?.deskSession() })
        shareClips = intake
        intake.start()
    }

    private func apply() {
        // The session of the desk without a window follows the search settings like a window does (#907).
        standalone?.setEnrichment(SearchSettings.enrichment)
        standalone?.setReadsAttachments(SearchSettings.readsAttachments)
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
        guard let button = item?.button else { return }
        // The overlay is in the button only while a badge is shown (#1069).
        MenuBarIconOverlayView.show(badge.map(MenuBarIcon.badgeImage), size: MenuBarIcon.size, in: button)
        button.setAccessibilityValue(badge?.label)
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        let press = closingPress
        closingPress = nil
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showMenu()
        } else if !CaptureDesk.closedByThisClick(press, count: Self.pressCount(), iconFrame: iconFrame()) {
            togglePopover(mode: .note)
        }
    }

    // MARK: Desk

    private func togglePopover(mode: CaptureDeskModel.Mode) {
        if panel != nil {
            closeDesk()
            return
        }
        guard let button = item?.button, let appearance else { return }
        deskModel.mode = mode
        deskModel.onNoteShown = { [weak self] in self?.takeKeyboard() }
        let host = NSHostingController(rootView: AnyView(EmptyView()))
        let panel = DeskPanel(contentViewController: host)
        // Closes the panel that made this view, not the one that is open by the time an action finishes.
        host.rootView = AnyView(
            CaptureDeskView(
                model: deskModel, openInApp: { [weak self] in self?.openCaptureInApp() },
                close: { [weak self, weak panel] in
                    if let self, let panel, panel === self.panel { self.closeDesk() }
                },
                openTaskNote: { [weak self] path, session in self?.openInDeskVault(path, in: session) }
            ).environment(appearance))
        panel.place(under: button, size: CaptureDesk.size(for: mode))
        self.panel = panel
        panel.orderFrontRegardless()
        // Only this window is key; the app is not activated, so no other window of the app comes forward.
        takeKeyboard()
        watchClicksOutside()
        // The previous target goes at once: the vault may take a moment to open, and Return must not write to the old one.
        deskModel.close()
        Task { await deskModel.load(from: await deskSession(), target: CaptureDesk.storedTarget()) }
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
        // Opens the desk, or closes it when it is already open.
        case .quickNote: togglePopover(mode: .note)
        case .newTask:
            // A desk open for the note gives way to the task.
            if panel != nil, deskModel.mode != .task { closeDesk() }
            togglePopover(mode: .task)
        // The desk would stay over the note that opens.
        case .newNote:
            closeDesk()
            perform(.newNote)
        case .today:
            closeDesk()
            perform(.openToday)
        case .search:
            openWindow(focus: .search)
        }
    }

    /// Writes the desk before the app quits; the names of the notes whose text could be kept nowhere.
    func flushDeskForQuit() -> [String] { deskModel.flushForQuit() }

    /// The user did not quit after all: an open desk, which the flush closed, shows its note again.
    func quitWasCancelled() {
        guard panel != nil else { return }
        let target = CaptureDesk.storedTarget()
        Task { await deskModel.load(from: await deskSession(), target: target) }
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
            Task { await window.openAfterRefresh(path, asNewNote: asNewNote) }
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
                    await model.open(recent: recent)
                    if model.session?.vault.id == id {
                        await model.session?.openAfterRefresh(path, asNewNote: asNewNote)
                    }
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
        standalone.shutdown()
        self.standalone = nil
    }

    /// A window that has the vault of the standalone session open takes over (its session synchronizes): the
    /// standalone one stops, so the vault is never synchronized twice.
    private func retireStandalone(ifOpenInWindow id: UUID?) {
        guard let standalone, let id, standalone.session?.vault.id == id,
            NoteLinkOpener.shared.openModels.contains(where: { $0 !== standalone && $0.session?.vault.id == id })
        else { return }
        standalone.shutdown()
        self.standalone = nil
    }

    /// The session the desk writes to; without a window the vault is opened by the icon itself.
    private func deskSession() async -> VaultSession? {
        retireStandalone(ifOpenInWindow: standalone?.session?.vault.id)
        if let session = deskSessionNow() { return session }
        let model = standalone ?? makeStandalone()
        standalone = model
        model.refreshRecents()
        // No window: the stored tabs are not changed, the start of a window decides about them.
        await model.restoreLastVault(start: .restoreTabs)
        return model.session
    }

    private func makeStandalone() -> AppModel {
        AppModel(
            store: UserDefaultsVaultStore(), welcomeNote: { WelcomeNote.localized() }, indexLocation: .standard,
            enrichment: SearchSettings.enrichment, readsAttachments: SearchSettings.readsAttachments,
            recentsStore: UserDefaultsNoteRecentsStore(),
            trashSweepStore: UserDefaultsTrashSweepStore(), gitSyncNoticeStore: UserDefaultsGitSyncNoticeStore(),
            // The same synchronization as in a window: text typed into the desk without a window goes out at once.
            lockServices: .app, syncServices: RootView.syncServices,
            applicationSupport: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
            agentTokens: .live)
    }

    // MARK: Menu

    private func showMenu() {
        closeDesk()
        guard let item else { return }
        let session = deskSessionNow()
        // Without a window the remembered vaults are read from the store: the menu is there for the last vault.
        let model = NoteLinkOpener.shared.activeModel ?? standalone ?? makeStandalone()
        if standalone == nil, NoteLinkOpener.shared.activeModel == nil { standalone = model }
        model.refreshRecents()
        let notes = (session?.recentPaths ?? []).map {
            CaptureDesk.RecentNote(path: $0, title: (VaultPath.name(of: $0) as NSString).deletingPathExtension)
        }
        let entries = CaptureDesk.menu(recents: notes, hasVault: session != nil || !model.recents.isEmpty)
        let menu = NSMenu()
        build(entries, into: menu, dailyNotes: session?.dailyNotesEnabled ?? true)
        menu.delegate = self
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    func menuWillOpen(_ menu: NSMenu) { GlobalShortcut.shared.menuIsOpen = true }

    func menuDidClose(_ menu: NSMenu) { GlobalShortcut.shared.menuIsOpen = false }

    private func build(_ entries: [CaptureDesk.MenuEntry], into menu: NSMenu, dailyNotes: Bool) {
        for entry in entries {
            switch entry {
            case .separator:
                menu.addItem(.separator())
            case .action(let action, let title, let isEnabled):
                let item = ClosureMenuItem(title: Self.text(title)) { [weak self] in self?.perform(action) }
                item.isEnabled = isEnabled
                if let shortcut = CaptureDesk.menuShortcut(
                    for: action, dailyNotesEnabled: dailyNotes, layoutSign: GlobalShortcut.sign
                ) {
                    Self.show(shortcut, beside: item)
                }
                menu.addItem(item)
            case .submenu(let title, let entries):
                let item = NSMenuItem(title: Self.text(title), action: nil, keyEquivalent: "")
                let submenu = NSMenu()
                build(entries, into: submenu, dailyNotes: dailyNotes)
                item.submenu = submenu
                item.isEnabled = !entries.isEmpty
                menu.addItem(item)
            }
        }
    }

    private static func show(_ shortcut: CaptureDesk.Shortcut, beside item: NSMenuItem) {
        guard let key = shortcut.keyEquivalent else { return }
        item.keyEquivalent = key
        item.keyEquivalentModifierMask = flags(of: shortcut)
        // The recorded sign is already the one of the layout.
        item.allowsAutomaticKeyEquivalentLocalization = false
    }

    private static func flags(of shortcut: CaptureDesk.Shortcut) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if shortcut.modifiers & CaptureDesk.Shortcut.command != 0 { flags.insert(.command) }
        if shortcut.modifiers & CaptureDesk.Shortcut.option != 0 { flags.insert(.option) }
        if shortcut.modifiers & CaptureDesk.Shortcut.control != 0 { flags.insert(.control) }
        if shortcut.modifiers & CaptureDesk.Shortcut.shift != 0 { flags.insert(.shift) }
        return flags
    }

    private static func text(_ title: CaptureDesk.MenuTitle) -> String {
        switch title {
        case .newNote: String(localized: "New Note")
        case .addTask: String(localized: "Add Task…")
        case .openToday: String(localized: "Open Today's Note")
        case .recentNotes: String(localized: "Recent Notes")
        case .search: String(localized: "Search…")
        case .openApp: String(localized: "Open Note62")
        case .settings: String(localized: "Settings…")
        case .quit: String(localized: "Quit Note62")
        case .literal(let text): text
        }
    }

    private func perform(_ action: CaptureDesk.MenuAction) {
        // The note or the search asked for must not stay behind the Settings window.
        switch action {
        case .newNote, .openToday, .openRecent, .search: SettingsWindowSizing.closeUnlessSheetOpen()
        case .addTask, .openApp, .openSettings, .quit: break
        }
        switch action {
        case .newNote:
            Task {
                guard let session = await deskSession(),
                    let path = await session.createNote(
                        named: String(localized: "Untitled"), in: session.captureFolder, opening: false)
                else { return }
                openInDeskVault(path, in: session, asNewNote: true)
            }
        case .addTask:
            togglePopover(mode: .task)
        case .openToday:
            Task {
                guard let session = await deskSession(), let path = await session.openDailyNote(reveal: false)
                else { return }
                openInDeskVault(path, in: session)
            }
        case .openRecent(let path):
            Task {
                guard let session = await deskSession() else { return }
                openInDeskVault(path, in: session)
            }
        case .search:
            withWindowSession { _ in NotificationCenter.default.post(name: .menuBarSearch, object: nil) }
        case .openApp:
            showApp()
        case .openSettings:
            showApp(window: false)
            // The supported way is the `openSettings` action of SwiftUI, handed over by a window of the app; the
            // responder action of the system is only the fallback.
            if let openSettings {
                openSettings()
            } else {
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
        case .quit:
            NSApp.terminate(nil)
        }
    }

    // MARK: Windows

    /// Brings the app forward. Without a window of the editor (the Licenses or About window is none) the main window
    /// scene is opened.
    private func showApp(window: Bool = true) {
        NSApp.activate(ignoringOtherApps: true)
        guard window, NoteLinkOpener.shared.openModels.isEmpty else { return }
        if let openMainWindow {
            openMainWindow()
        } else {
            NSWorkspace.shared.open(Bundle.main.bundleURL)
        }
    }

    /// Runs `body` with the session of a window, waiting a few seconds for the window to come up when there is none.
    private func withWindowSession(_ body: @escaping @MainActor (VaultSession) -> Void) {
        showApp()
        Task {
            for _ in 0..<50 {
                if let session = NoteLinkOpener.shared.activeModel?.session {
                    body(session)
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }
}

// MARK: - The window of the icon

extension MenuBarController {
    /// Opens the window under the icon with the caret where asked; an open window stays. The window of #1303, with
    /// its search, is not there yet: the desk opens.
    func openWindow(focus: MenuWindow.Focus) {
        if panel == nil { togglePopover(mode: focus == .newTask ? .task : .note) }
    }
}

// MARK: - The click that closed the desk

extension MenuBarController {
    private static func pressCount() -> UInt32 {
        CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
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

/// The window of the desk under the icon: a panel that does not activate the app when it takes the keyboard.
private final class DeskPanel: NSPanel {
    private static let size = NSSize(width: 500, height: 400)

    init(contentViewController: NSViewController) {
        super.init(
            contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        self.contentViewController = contentViewController
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        contentView?.wantsLayer = true
        contentView?.layer?.cornerRadius = 10
        contentView?.layer?.masksToBounds = true
        setContentSize(Self.size)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Puts the panel under the icon, inside the visible part of its screen.
    func place(under button: NSStatusBarButton, size: CGSize) {
        setContentSize(size)
        guard let window = button.window else { return }
        let icon = window.convertToScreen(button.convert(button.bounds, to: nil))
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? icon
        let x = min(max(icon.midX - size.width / 2, visible.minX + 8), visible.maxX - size.width - 8)
        setFrameOrigin(NSPoint(x: x, y: icon.minY - size.height - 4))
    }
}

extension Notification.Name {
    /// The menu of the icon asks the window in front to open the search of the vault.
    static let menuBarSearch = Notification.Name("Note62.menuBarSearch")
}

/// A menu item that runs a closure.
private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func run() { handler() }
}
