import AppKit
import EditorKit
import LockKit
import SharedUI
import SwiftUI
import SyncKit

/// Content of one window (made by `MainWindowRoot`): the welcome screen until a vault is open, then the three column window.
struct RootView: View {
    @Bindable var model: AppModel
    /// The window took over a vault that was open without one (``MainWindowRoot``): it is filled already.
    let isStarted: Bool
    /// The window closes: its vault stays open in the background (`true`) or is closed. May be called more than once.
    let close: @MainActor () -> Bool
    /// Shown after the installation; what the user chooses afterwards is kept, as with the sidebar.
    @AppStorage("agentPanelVisible") private var agentPanelVisible = true
    /// The tab the panel was left on; a vault with an agent set up opens it on the agent (`MainWindowView.makeAgent`).
    @AppStorage("inspectorTab") private var inspectorTab = InspectorTab.outline
    @AppStorage(RibbonLabels.storageKey) private var ribbonShowsLabels = RibbonLabels.shownByDefault
    @State private var overlay: WindowOverlay?
    @AppStorage(ViewMode.storageKey) private var viewMode = ViewMode.editor
    @AppStorage(SearchSettings.enrichmentKey) private var searchByMeaning = true
    @AppStorage(SearchSettings.attachmentsKey) private var searchesAttachments = true
    @Environment(AppearanceModel.self) private var appearance
    @Environment(ActiveSync.self) private var activeSync
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.controlActiveState) private var controlActiveState

    /// The mode of the note on screen: an entry opened from the timeline of a journal has its own.
    private var shownMode: Binding<ViewMode> { model.session?.shownMode($viewMode) ?? $viewMode }

    // The body is in four parts: as one expression it takes the compiler too long to type-check.
    var body: some View {
        lifecycle(activeVault(scene(content)))
    }

    private var content: some View {
        Group {
            switch model.phase {
            case .welcome:
                WelcomeView(model: model)
            case .opening:
                ProgressView("Opening vault…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .vault(let session):
                MainWindowView(
                    session: session, model: model, agentPanelVisible: $agentPanelVisible, inspectorTab: $inspectorTab,
                    viewMode: shownMode, overlay: $overlay)
            }
        }
        .frame(minWidth: ribbon.windowMinWidth, minHeight: 440)
    }

    private var ribbon: RibbonMetrics {
        RibbonMetrics(showsLabels: ribbonShowsLabels, style: appearance.active(colorScheme, contrast).theme.style)
    }

    private func scene(_ content: some View) -> some View {
        content
            // The theme: forced light or dark, and the accent color of the app (docs/14).
            .preferredColorScheme(appearance.preferredColorScheme)
            .appIconLines(of: appearance.active(colorScheme, contrast), contrast)
            .tint(appearance.active(colorScheme, contrast).tint)
            .modifier(McpAttachment(model: model, close: close))
            .modifier(
                DockBadgeModifier(activeSync: activeSync, session: model.session, isWelcome: isWelcome, close: close)
            )
            .taskNotifications(for: model)
            .noteLinks(for: model)
            // The setting of the search by meaning takes effect in the open vault at once (Settings › Search).
            .onChange(of: searchByMeaning) { model.setEnrichment(SearchSettings.enrichment) }
            // Settings › Attachments: the reading of the text of attachments follows at once too.
            .onChange(of: searchesAttachments) { model.setReadsAttachments(searchesAttachments) }
            .focusedSceneValue(\.appModel, model)
            .focusedSceneValue(\.agentPanelVisible, model.session == nil ? nil : $agentPanelVisible)
            .focusedSceneValue(\.inspectorTab, model.session == nil ? nil : $inspectorTab)
            .focusedSceneValue(\.viewMode, model.session == nil ? nil : shownMode)
            .focusedSceneValue(\.overlay, model.session == nil ? nil : $overlay)
            .modifier(DefaultViewModeApplier(session: model.session, viewMode: $viewMode))
    }

    private var isWelcome: Bool {
        if case .welcome = model.phase { true } else { false }
    }

    private func activeVault(_ content: some View) -> some View {
        content
            // The Settings window works on the vault of the window the user is in: it follows a vault that opens or
            // closes in a window and a window that comes to the front (`ActiveVaultPolicy`).
            .onChange(of: model.session.map(ObjectIdentifier.init), initial: true) { old, _ in
                updateActiveVault(.sessionChanged(previous: old))
            }
            .onChange(of: controlActiveState) {
                if controlActiveState == .key { updateActiveVault(.windowBecameKey) }
            }
    }

    private func updateActiveVault(_ event: ActiveVaultPolicy.Event) {
        let action = ActiveVaultPolicy.action(
            for: event, window: model.session.map(ObjectIdentifier.init),
            active: activeSync.session.map(ObjectIdentifier.init), isKey: controlActiveState == .key)
        switch action {
        case .adopt:
            activeSync.service = model.session?.sync
            activeSync.session = model.session
        case .release:
            activeSync.service = nil
            activeSync.session = nil
        case .keep:
            break
        }
    }

    private func lifecycle(_ content: some View) -> some View {
        content
            // Nothing typed is lost: the note is written when the app goes to the background or quits.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                model.session?.openNote?.saveNow()
            }
            // The task views are relative to today: back in the app, the counts are read again.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                model.session?.refreshTaskCounts()
                // A vault restored from the Trash in Finder is available again.
                Task { await model.refreshTrashedRecents() }
                model.session?.sync?.appDidBecomeActive()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                model.shutdown()
            }
            .alert(
                OpenFailureText.title(model.failure),
                isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } }),
                presenting: model.failure
            ) { failure in
                // A vault in the Trash: the folder can be restored in Finder, or the entry removed from the list.
                if case .inTrash(_, let vaultID?) = failure {
                    Button("Remove from List", role: .destructive) { model.forget(vaultID: vaultID) }
                }
                if failure.canRetry {
                    Button("Try Again") { Task { await model.retryOpening() } }
                }
                Button("OK", role: .cancel) {}
            } message: { failure in
                Text(OpenFailureText.message(failure))
            }
            .sheet(isPresented: $model.isCreatingVault) {
                NewVaultSheet(appModel: model).themedSheet()
            }
            .onReceive(DefaultsChanges.shared.publisher) { _ in
                model.refreshRecents()
            }
            // Typed text that cannot be written is not dropped without asking (docs/09).
            .background(WindowCloseGuard(model: model))
            .task {
                model.confirmDiscard = { LeaveQuestion.discards($0) }
                await start()
            }
            .onDisappear { _ = close() }
    }

    /// The model of a window, also of a vault that is open without one until a window takes it (`WindowlessVault`).
    static func makeModel() -> AppModel {
        AppModel(
            store: UserDefaultsVaultStore(), welcomeNote: { WelcomeNote.localized() }, indexLocation: .standard,
            enrichment: SearchSettings.enrichment, readsAttachments: SearchSettings.readsAttachments,
            recentsStore: UserDefaultsNoteRecentsStore(), workspaceStore: workspaceStore,
            trashSweepStore: UserDefaultsTrashSweepStore(), gitSyncNoticeStore: UserDefaultsGitSyncNoticeStore(),
            lockServices: .app, syncServices: syncServices,
            applicationSupport: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
            agentTokens: .live)
    }

    /// Tabs and expanded folders are remembered per vault. Debug runs on a folder given with `-N62OpenVault` leave
    /// no trace (a copy of a vault has the same ID as the original).
    private static var workspaceStore: (any WorkspaceStore)? {
        #if DEBUG
        let defaults = UserDefaults.standard
        if defaults.string(forKey: "N62OpenVault") != nil, !defaults.bool(forKey: "N62Remember") { return nil }
        #endif
        return UserDefaultsWorkspaceStore()
    }

    /// Accounts of the vaults in `Application Support`, the secrets in the Keychain. Debug runs with
    /// `-N62DebugSync` use a server in memory (see `DebugSync`).
    static var syncServices: SyncServices {
        #if DEBUG
        if DebugSync.isOn { return DebugSync.services() }
        #endif
        return SyncServices.live()
    }

    private func didStart() {
        // Not a window that closed meanwhile: its model may live on in the background.
        if !Task.isCancelled { NoteLinkOpener.shared.register(model) }
        MenuBarController.shared.windowless.windowDidStart(model)
    }

    private func start() async {
        // Links `note62://open?…` wait until the window has restored its vault (also after a debug run's return).
        defer { didStart() }
        guard !isStarted else { return }
        #if DEBUG
        DebugScreenshot.scheduleIfRequested()
        DebugSync.openSettingsIfRequested()
        // Automation and screenshots: `-N62OpenVault <folder> [-N62OpenNote <path in vault>] [-N62Agent YES]`.
        if let folder = UserDefaults.standard.string(forKey: "N62OpenVault") {
            let started = ContinuousClock.now
            // Measures how long the main thread was blocked while the vault was loading.
            let heartbeat = Task { () -> Duration in
                var longest = Duration.zero
                var last = ContinuousClock.now
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(10))
                    longest = max(longest, ContinuousClock.now - last - .milliseconds(10))
                    last = ContinuousClock.now
                }
                return longest
            }
            await model.open(
                folder: URL(fileURLWithPath: folder, isDirectory: true),
                remember: UserDefaults.standard.bool(forKey: "N62Remember"))
            if let prefix = UserDefaults.standard.string(forKey: "N62Screenshot") {
                let elapsed = ContinuousClock.now - started
                heartbeat.cancel()
                let stall = await heartbeat.value
                try? "opened in \(elapsed), longest main thread stall \(stall)\n".write(
                    toFile: prefix + "-time.txt", atomically: true, encoding: .utf8)
            }
            heartbeat.cancel()
            if let note = UserDefaults.standard.string(forKey: "N62OpenNote") {
                // `-N62OpenLine <n>` selects that (0-based) line, like a search result does.
                let line = UserDefaults.standard.string(forKey: "N62OpenLine").flatMap { Int($0) }
                if model.session?.root.item(at: note)?.kind == .attachment {
                    model.session?.reveal(note)
                } else {
                    model.session?.open(note, line: line.map { .disk(DiskLine($0)) })
                }
            }
            // `-N62OpenTabs a.md,b.md` opens every note in a tab of its own (the last one is active).
            if let tabs = UserDefaults.standard.string(forKey: "N62OpenTabs") {
                for path in tabs.split(separator: ",").map(String.init) { model.session?.open(path, inNewTab: true) }
            }
            // `-N62OpenDaily YES` opens (and creates) today's daily note, `-N62NewFromTemplate <path>` creates a note
            // from that template.
            if UserDefaults.standard.bool(forKey: "N62OpenDaily") { await model.session?.openDailyNote() }
            openDebugView()
            if let template = UserDefaults.standard.string(forKey: "N62NewFromTemplate") {
                await model.session?.createNote(fromTemplate: template, named: "Untitled")
            }
            if let panel = UserDefaults.standard.string(forKey: "N62Panel").flatMap(InspectorTab.init) {
                inspectorTab = panel
            }
            if let mode = UserDefaults.standard.string(forKey: "N62ViewMode").flatMap(ViewMode.init) { viewMode = mode }
            // The flags only open the panel: without them it stays as the user left it.
            let asksForPanel = UserDefaults.standard.string(forKey: "N62Panel") != nil
            if UserDefaults.standard.bool(forKey: "N62Agent") || asksForPanel {
                agentPanelVisible = true
            }
            // `-N62Overlay quickOpen|search|commands` (with `-N62Query <text>`) opens a panel once the index is
            // ready; the state of the index goes to `<prefix>-index.txt` with `-N62Screenshot`.
            await model.session?.waitForIndex()
            if let prefix = UserDefaults.standard.string(forKey: "N62Screenshot"), let session = model.session {
                try? "index: \(session.indexState), revision \(session.indexRevision)\n".write(
                    toFile: prefix + "-index.txt", atomically: true, encoding: .utf8)
            }
            if let panel = UserDefaults.standard.string(forKey: "N62Overlay").flatMap(WindowOverlay.init) {
                overlay = panel
            }
            return
        }
        #endif
        await model.startWindow()
    }

    #if DEBUG
    /// Debug runs: opens the view that `-N62ViewDefinition`, `-N62OpenView` or `-N62TaskView` asks for.
    private func openDebugView() {
        // `-N62OpenView table|noteBoard|taskBoard|calendar` opens a new view, `-N62ViewDefinition "<text>"` (lines
        // separated by `\n`) opens one made from that definition (docs/18).
        if let definition = UserDefaults.standard.string(forKey: "N62ViewDefinition") {
            model.session?.openNewView(definition: definition.replacingOccurrences(of: "\\n", with: "\n"))
        } else if let kind = UserDefaults.standard.string(forKey: "N62OpenView").flatMap(NewViewKind.init) {
            model.session?.openNewView(kind)
        }
        // `-N62DebugSwitchNote <path>` opens that note 5 s after the start (a switch from the open note, to look at
        // the preview while it changes; with `-N62Screenshot` it is drawn between the two screenshots).
        if let path = UserDefaults.standard.string(forKey: "N62DebugSwitchNote") {
            Task {
                try? await Task.sleep(for: .seconds(5.5))
                model.session?.open(path, line: nil)
            }
        }
        // `-N62TaskView today|overdue|upcoming|in-progress|no-date|postponed|done|by-area|by-priority|tag:<name>` shows a view of tasks.
        if let name = UserDefaults.standard.string(forKey: "N62TaskView") {
            let kinds: [String: TaskViewKind] = [
                "today": .today, "overdue": .overdue, "upcoming": .upcoming, "in-progress": .inProgress,
                "no-date": .noDate, "postponed": .postponed, "done": .done, "by-area": .byArea,
                "by-priority": .byPriority,
            ]
            if let kind = kinds[name] ?? (name.hasPrefix("tag:") ? .tag(String(name.dropFirst(4))) : nil) {
                model.session?.showTaskView(kind)
            }
        }
    }
    #endif
}

/// The MCP server works on the vault (and its live index) of the window that was in front last (docs/08).
private struct McpAttachment: ViewModifier {
    let model: AppModel
    let close: @MainActor () -> Bool
    @Environment(McpServerModel.self) private var mcp
    @Environment(AgentSettingsModel.self) private var agentSettings
    @Environment(\.controlActiveState) private var controlActiveState

    func body(content: Content) -> some View {
        content
            .task {
                mcp.follow(agentSettings)
                mcp.startIfEnabled()
            }
            .onChange(of: model.session?.index.map(ObjectIdentifier.init), initial: true) {
                // A background window whose index opens late must not take the server from the front one.
                mcp.attach(session: model.session, owner: model, isForeground: controlActiveState == .key)
                MenuBarController.shared.windowDidOpen(model.session?.vault.id)
            }
            .onChange(of: controlActiveState) {
                if controlActiveState == .key { mcp.attach(session: model.session, owner: model) }
            }
            .onDisappear { mcp.detach(owner: model, staysOpen: close()) }
    }
}
