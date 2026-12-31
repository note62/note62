import AgentKit
import AppKit
import LockKit
import PreviewKit
import SharedUI
import SwiftUI
import TasksKit
import ThemeKit

/// The window with a vault: the top bar over sidebar | note | agent panel (docs/09).
///
/// The top bar, the sidebar and the tabs are drawn by the app (`TopBarView`, `SidebarView`, `TabBarView`), because
/// the design differs from the system toolbar and sidebar. The agent panel has its own divider. The window has no
/// title bar of its own: `WindowChrome` puts the traffic lights into the top bar.
struct MainWindowView: View {
    let session: VaultSession
    let model: AppModel
    @Binding var agentPanelVisible: Bool
    @Binding var inspectorTab: InspectorTab
    @Binding var viewMode: ViewMode
    @Binding var overlay: WindowOverlay?
    @State private var host = PreviewHost()
    @State private var lockFlow: LockFlow?
    @State var refactor: RefactorModel?
    /// The dialog that asks for the name of a new note or diagram.
    @State var newItem: NewItemModel?
    @State var trashing = ItemTrashing()
    @State private var journalExport = JournalExportModel()
    /// The text the search of the vault starts with (a tag clicked in the right panel).
    @State private var searchSeed = ""
    @AppStorage(EditorSetting.lineNumbersKey) private var lineNumbers = true
    @AppStorage("sidebarVisible") private var sidebarVisible = true
    @AppStorage(SidebarSection.storageKey) private var sidebarSection = SidebarSection.files
    /// The floating layer of the hidden sidebar is open; it is never remembered.
    @State private var sidebarLayerOpen = false
    @State var ribbonOpensToday = false  // The layer of that click stays open (`tapRibbon`).
    /// The left panel follows the content in the middle (#488); the monitor tells it where the user works.
    @State private var follow = SidebarFollow()
    @State private var activity = PanelActivityMonitor()
    @AppStorage("sidebarWidth") private var sidebarWidth = PanelWidth.sidebarDefault
    @AppStorage("agentPanelWidth") private var agentPanelWidth = PanelWidth.agentDefault
    @State private var isFullScreen = false
    /// The conversation with the agent: it lives with the window, so hiding the panel or switching its tab keeps it.
    @State var agent: AgentPanelModel?
    @Environment(AgentSettingsModel.self) private var agentSettings
    @Environment(McpServerModel.self) private var mcp
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var clampedSidebarWidth: CGFloat {
        CGFloat(min(max(sidebarWidth, PanelWidth.sidebarRange.lowerBound), PanelWidth.sidebarRange.upperBound))
    }

    private var clampedAgentWidth: CGFloat {
        CGFloat(min(max(agentPanelWidth, PanelWidth.agentRange.lowerBound), PanelWidth.agentRange.upperBound))
    }

    /// The colors of the window around the editor, from the theme.
    private var chrome: ChromePalette { ChromePalette(appearance.active(colorScheme, contrast)) }

    /// The palettes of the frame and of the page (the note surface): the active tab, the bar of the note and the
    /// lists of tasks take the second one.
    private var palettes: WindowPalettes {
        WindowPalettes(
            app: appearance.active(colorScheme, contrast), surface: appearance.surface(colorScheme, contrast))
    }

    /// The theme of the note surface of this window (export) and the one for paper.
    private var themes: NoteThemes {
        NoteThemes(surface: appearance.surface(colorScheme, contrast), printing: appearance.printing())
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                RibbonView(
                    session: session, isFullScreen: isFullScreen, shownSection: sidebarLayout.shownSection,
                    tapSection: tapRibbon, overlay: $overlay,
                    lockFlow: $lockFlow
                ).chromeArea(.rail)
                if sidebarVisible {
                    SidebarView(
                        session: session, model: model, section: sidebarSection, width: clampedSidebarWidth,
                        lockFlow: $lockFlow, refactor: $refactor, unpin: { changeSidebar { $0.unpin() } },
                        openTag: showTag
                    )
                    .chromeArea(.sidebar).marksPanel(for: activity)
                    PanelDivider(
                        width: $sidebarWidth, side: .leading, range: PanelWidth.sidebarRange,
                        defaultWidth: PanelWidth.sidebarDefault, label: "Resize Sidebar")
                }
                NoteDetailView(
                    session: session, mode: $viewMode, sidebarVisible: sidebarVisible,
                    agentPanelVisible: $agentPanelVisible, overlay: $overlay, isFullScreen: isFullScreen,
                    host: host, activity: activity, contextMenu: { editorContextMenu() }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .marksContent(for: activity)
                .overlay(alignment: .topLeading) { sidebarLayer }
                if agentPanelVisible {
                    PanelDivider(
                        width: $agentPanelWidth, side: .trailing, range: PanelWidth.agentRange,
                        defaultWidth: PanelWidth.agentDefault, label: "Resize Agent Panel")
                    InspectorPanel(
                        session: session, agent: agent, tab: $inspectorTab, mode: viewMode, host: host,
                        hide: { agentPanelVisible = false }
                    )
                    .chromeArea(.inspector).frame(width: clampedAgentWidth)
                }
            }
            WindowStatusBar(
                session: session, agent: agent, mode: viewMode, section: sidebarSection, openTag: showTag
            ) { card in
                inspectorTab = card
                agentPanelVisible = true
            }
            .chromeArea(.statusBar)
        }
        .background { WindowChrome(isFullScreen: $isFullScreen).allowsHitTesting(false) }
        .background(chrome.background)
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.chrome, chrome)
        .environment(\.windowPalettes, palettes)
        .navigationTitle(session.vault.name)
        .withoutWindowToolbarChrome()
        .onAppear {
            TextSizeControl.startMonitoring()
            connectLinks()
            activity.start(
                overlayActive: { overlay != nil },
                panelUsed: { follow.panelUsed(at: Date()) }, contentClicked: { followContent(afterClick: true) })
        }
        .onDisappear { activity.stop() }
        .modifier(GitStateFollowing(session: session))
        .onChange(of: ObjectIdentifier(session), initial: true) {
            // The mode can belong to an entry of this session (VaultSession.shownMode).
            host.showEditor = { viewMode = .editor }
            makeAgent()
        }
        .onDisappear { mcp.revokeScope(for: session) }
        .modifier(ShutdownOnQuit(agent: agent))
        .overlay(alignment: .bottom) { RefactorUndoBar(session: session) }
        .animation(.easeOut(duration: 0.15), value: session.showsRefactorBar)
        .alert(
            "The attachment cannot be stored",
            isPresented: Binding(
                get: { session.attachmentFailure != nil }, set: { if !$0 { session.attachmentFailure = nil } }),
            presenting: session.attachmentFailure
        ) { _ in
            Button("OK") {}
        } message: { failure in
            if let name = failure.name {
                Text("“\(name)”: \(failure.message)")
            } else {
                Text(failure.message)
            }
        }
        .focusedSceneValue(\.sidebarVisible, dockedBinding)
        .sidebarRequests(session, revealAction)
        .onChange(of: contentKey) {
            if ribbonOpensToday { ribbonOpensToday = false } else { changeSidebar { $0.contentChanged() } }
            followContent(afterClick: false)
            // A file from outside the vault shows the tree of notes, a hidden panel opens its layer (#820).
            if session.externalFile != nil { revealFiles() }
        }
        .onChange(of: ObjectIdentifier(session)) { changeSidebar(restoresFocus: false) { $0.closeLayer() } }
        .overlay { overlayPanel }
        // The search started from the panel (a tag) belongs to it: what it opens does not move the panel (#488).
        .onChange(of: overlay) { old, new in
            if old == .search || new == .search { follow.searchOverlayChanged(isOpen: new == .search, at: Date()) }
        }
        .animation(.easeOut(duration: 0.12), value: overlay)
        .animation(.easeOut(duration: 0.12), value: sidebarLayerOpen)
        #if DEBUG
        .task { await debugExport() }
        #endif
        .focusedSceneValue(\.noteActions, NoteExport.actions(session: session, host: host, themes: themes))
        .environment(\.windowNoteActions, NoteExport.actions(session: session, host: host, themes: themes))
        .modifier(FilePrintSupport(session: session, host: host, themes: themes))
        .modifier(JournalExportSupport(model: journalExport, session: session, host: host, themes: themes))
        .focusedSceneValue(\.lockFlow, $lockFlow)
        .lockDialogs(session: session, flow: $lockFlow)
        .environment(\.lockFlowBinding, $lockFlow)
        .refactorSheet(session: session, model: $refactor, lockFlow: $lockFlow)
        .sheet(item: $newItem) { item in
            NewItemSheet(model: item, showHabit: session.showHabit(atPath:)) { newItem = nil }.solidPopover()
        }
        .journalDialogs(session: session, refactor: $refactor, lockFlow: $lockFlow)
        .focusedSceneValue(\.newItem, $newItem)
        .environment(\.newItemBinding, $newItem)
        .trashBrowser(of: session)
        .itemManagement(session, model: trashing, refactor: $refactor, lockFlow: $lockFlow, newItem: $newItem)
        .lockLifecycle(session: session)
        // Again over everything: the panels laid over the window (search, palette), the undo bar and the sheets
        // are outside the first one and would fall back to the light colors (docs/09).
        .environment(\.chrome, chrome)
        .environment(\.windowPalettes, palettes)
        #if DEBUG
        .task { await debugLock() }
        .task { await debugRefactor() }
        #endif
    }

    /// A conversation for the vault of this window (a new vault in the window starts a new one).
    private func makeAgent() {
        agent?.shutdown()
        #if DEBUG
        let factory = AgentDemo.isOn ? AgentDemo.makeFactory() : nil
        let scripted = AgentDemo.makeACP(vault: session.vault)
        #else
        let factory: AgentPanelModel.ProviderFactory? = nil
        #endif
        let mcpServers: @MainActor (ACPAgentCapabilities) -> [ACPMCPServer] = { [mcp] in
            mcp.acpServers(for: session, capabilities: $0)
        }
        #if DEBUG
        // The demos never touch the real history: they write to a folder the debug run throws away.
        let history = AgentDemo.historyDirectory ?? AgentPanelModel.historyDirectory(for: session.vault)
        let panel =
            scripted.map {
                AgentPanelModel(
                    session: session, settings: agentSettings, providerFactory: factory, acpLauncher: $0.launcher,
                    isSandboxed: false, mcpServers: mcpServers, historyDirectory: history)
            }
            ?? AgentPanelModel(
                session: session, settings: agentSettings, providerFactory: factory, mcpServers: mcpServers,
                historyDirectory: history)
        #else
        let panel = AgentPanelModel.forBuild(
            session: session, settings: agentSettings, providerFactory: factory, mcpServers: mcpServers,
            historyDirectory: AgentPanelModel.historyDirectory(for: session.vault))
        #endif
        agent = mcp.track(panel.checkingForAgentUpdates())
        Task { await openOnLastUsed(panel, settings: agentSettings) }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "N62AgentDemoHistory") { panel.seedDemoHistory(czech: AgentDemo.czech) }
        Task { await AgentDemo.ask(panel, vault: session.vault) }
        #endif
    }

    /// What links and tags in a note need from the app: opening them, and the text of the create suggestion.
    private func connectLinks() {
        session.attachmentOpener = { path in AttachmentOpener.open(path, in: session) }
        session.tagOpener = { showTag($0) }
        session.attachmentPicker = { path in AttachmentPicker.present(for: path, in: session) }
        session.createNoteSuggestionTitle = { String(localized: "Create note “\($0)”") }
        var texts = TaskTexts()
        texts.overdue = String(localized: "Overdue")
        texts.today = String(localized: "Today")
        texts.queryError = Self.taskQueryErrorText
        session.taskTexts = texts
        session.viewBlockTexts = .localized()
    }

    @ViewBuilder private var overlayPanel: some View {
        if let overlay {
            OverlayBackdrop(onClose: closeOverlay) {
                switch overlay {
                case .quickOpen:
                    QuickOpenView(session: session, initialQuery: Self.debugQuery, onClose: closeOverlay)
                case .search:
                    VaultSearchView(
                        session: session, initialQuery: Self.debugQuery.isEmpty ? searchSeed : Self.debugQuery,
                        onClose: closeOverlay)
                case .commands:
                    CommandPaletteView(commands: commands, initialQuery: Self.debugQuery, onClose: closeOverlay)
                }
            }
            .id(overlay)
        }
    }

    #if DEBUG
    /// `-N62Export <file.html|file.pdf|file.docx>` writes the open note to that file once it is open and quits the app
    /// (an error goes to `<file>.error`; Debug builds, automation).
    private func debugExport() async {
        guard let target = UserDefaults.standard.string(forKey: "N62Export") else { return }
        for _ in 0..<100 where session.openNote == nil { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .seconds(1))
        guard let note = session.openNote else { return }
        let url = URL(fileURLWithPath: target)
        do {
            guard
                let exporter = host.makeExporter(
                    session: session, note: note.path, text: note.text, theme: themes.surface)
            else {
                throw PreviewExportError.noContent
            }
            try await NoteExport.write(.init(fileExtension: url.pathExtension), of: note, to: url, using: exporter)
        } catch {
            try? "\(error)".write(toFile: target + ".error", atomically: true, encoding: .utf8)
        }
        if UserDefaults.standard.string(forKey: "N62Screenshot") == nil { NSApp.terminate(nil) }
    }
    #endif

    /// Automation of locked notes (Debug builds): `-N62LockPassword <test password>` with `-N62LockNote <path>` sets
    /// the vault up with that password (when it has no keys) and locks the note; `-N62UnlockPassword <test password>`
    /// unlocks with it. Never use a real password: it would show up in the process list.
    private func debugLock() async {
        let defaults = UserDefaults.standard
        let note = defaults.string(forKey: "N62LockNote")
        let secret = defaults.string(forKey: "N62LockPassword")
        if let path = note, let password = secret {
            for _ in 0..<100 where session.root.item(at: path) == nil { try? await Task.sleep(for: .milliseconds(100)) }
            session.locks.refresh()
            if session.locks.state == .notConfigured {
                _ = try? await session.locks.setUp(password: password, withRecovery: false)
            }
            _ = try? await session.lockNote(path)
            session.open(path + "." + LockedFile.pathExtension)
        }
        if let password = defaults.string(forKey: "N62UnlockPassword") {
            try? await Task.sleep(for: .seconds(1))
            try? await session.locks.unlock(password: password)
        }
    }

    /// `-N62Rename "<path>|<new name>"` opens the rename dialog of that item with the new name (Debug builds,
    /// screenshots); `-N62RenameApply YES` confirms it a few seconds later, `-N62MoveTo "<path>|<folder>"` does the
    /// same for a move.
    private func debugRefactor() async {
        let defaults = UserDefaults.standard
        let rename = defaults.string(forKey: "N62Rename")
        let move = defaults.string(forKey: "N62MoveTo")
        guard let spec = rename ?? move else { return }
        let parts = spec.components(separatedBy: "|")
        guard parts.count == 2 else { return }
        await session.waitForIndex()
        try? await Task.sleep(for: .seconds(1))
        let model: RefactorModel?
        if rename != nil {
            model = session.renameModel(for: parts[0])
            model?.name = parts[1]
        } else {
            model = session.moveModel(for: parts[0], into: parts[1])
        }
        guard let model else { return }
        refactor = model
        await model.submit()
        if defaults.bool(forKey: "N62RenameApply") {
            try? await Task.sleep(for: .seconds(3))
            await model.confirm()
        }
    }

    /// `-N62Query <text>` fills the field of the panel that `-N62Overlay` opens (Debug builds, screenshots).
    private static var debugQuery: String {
        #if DEBUG
        UserDefaults.standard.string(forKey: "N62Query") ?? ""
        #else
        ""
        #endif
    }

    /// Light, dark or the system appearance, and a command for each theme of the current appearance.
    private var themeCommands: [PaletteCommand] {
        let current = appearance.appearance(system: colorScheme == .dark ? .dark : .light)
        let modes = AppearanceMode.allCases.map { mode in
            PaletteCommand(
                id: "appearance." + mode.rawValue, title: Self.modeTitle(mode),
                isEnabled: appearance.settings.mode != mode
            ) {
                appearance.setMode(mode)
            }
        }
        let selected = appearance.selectedTheme(for: current).id
        let themes = appearance.themes(for: current).map { theme in
            PaletteCommand(
                id: "theme." + theme.id, title: String(localized: "Theme: \(theme.localizedName())"),
                isEnabled: theme.id != selected
            ) {
                appearance.select(theme: theme.id, for: current)
            }
        }
        return modes + themes
    }

}

extension MainWindowView {
    /// The commands of the palette (docs/09): everything the menus offer, with the shortcuts.
    private var commands: [PaletteCommand] {
        let hasNote = session.openNote != nil
        let note = NoteExport.actions(session: session, host: host, themes: themes)
        let exportPDF =
            note?.exportPDF
            ?? JournalExport.command(journalExport, session: session, host: host, themes: themes)?.run
        return [
            PaletteCommand(id: "newNote", title: String(localized: "New Note"), shortcut: "⌘N") {
                newItem = session.newItemModel(.note)
            },
            insertBadgeCommand, insertAttachmentCommand, alignTableCommand,
            newDiagramCommand(.mermaid),
            newDiagramCommand(.plantuml),
            PaletteCommand(id: "newWindow", title: String(localized: "New Window"), shortcut: "⇧⌘N") {
                openWindow(id: WindowID.main)
            },
            PaletteCommand(id: "quickOpen", title: String(localized: "Quick Open…"), shortcut: "⌘O") {
                overlay = .quickOpen
            },
            PaletteCommand(id: "search", title: String(localized: "Search in Vault…"), shortcut: "⌘K") {
                overlay = .search
            },
            PaletteCommand(
                id: "closeTab", title: String(localized: "Close Tab"), shortcut: "⌘W", isEnabled: !session.tabs.isEmpty
            ) {
                session.closeActiveTab()
            },
            PaletteCommand(
                id: "nextTab", title: String(localized: "Next Tab"), shortcut: "⌃Tab", isEnabled: session.tabs.count > 1
            ) {
                session.nextTab()
            },
            PaletteCommand(
                id: "previousTab", title: String(localized: "Previous Tab"), shortcut: "⌃⇧Tab",
                isEnabled: session.tabs.count > 1
            ) {
                session.previousTab()
            },
            PaletteCommand(id: "back", title: String(localized: "Back"), shortcut: "⌘[", isEnabled: session.canGoBack) {
                session.goBack()
            },
            PaletteCommand(
                id: "forward", title: String(localized: "Forward"), shortcut: "⌘]", isEnabled: session.canGoForward
            ) {
                session.goForward()
            },
            PaletteCommand(
                id: "outline", title: String(localized: "Show Outline"), shortcut: "⌥⌘O", isEnabled: hasNote
            ) {
                InspectorTab.outline.toggle(visible: $agentPanelVisible, current: $inspectorTab)
            },
            PaletteCommand(
                id: "backlinks", title: String(localized: "Show Links"), shortcut: "⌥⌘B", isEnabled: hasNote
            ) {
                InspectorTab.links.toggle(visible: $agentPanelVisible, current: $inspectorTab)
            },
            PaletteCommand(
                id: "attachments", title: String(localized: "Show Attachments"), shortcut: "⌥⌘A", isEnabled: hasNote
            ) {
                InspectorTab.attachments.toggle(visible: $agentPanelVisible, current: $inspectorTab)
            },
            PaletteCommand(
                id: "noteDetails", title: String(localized: "Show Note Details"), shortcut: "⌥⌘I", isEnabled: hasNote
            ) {
                InspectorTab.note.toggle(visible: $agentPanelVisible, current: $inspectorTab)
            },
            PaletteCommand(
                id: "undoRefactor", title: String(localized: "Undo Rename or Move"),
                isEnabled: session.lastRefactor != nil
            ) {
                Task { try? await session.undoLastRefactor() }
            },
            PaletteCommand(id: "newVault", title: String(localized: "New Vault…")) {
                VaultActions.createNewVault(in: model)
            },
            PaletteCommand(id: "openFolder", title: String(localized: "Open Vault…"), shortcut: "⇧⌘O") {
                VaultActions.openExistingFolder(in: model)
            },
            PaletteCommand(id: "save", title: String(localized: "Save"), shortcut: "⌘S", isEnabled: hasNote) {
                session.openNote?.saveNow()
            },
            PaletteCommand(id: "exportHTML", title: String(localized: "Export as HTML…"), isEnabled: note != nil) {
                note?.exportHTML()
            },
            PaletteCommand(id: "exportPDF", title: String(localized: "Export as PDF…"), isEnabled: exportPDF != nil) {
                exportPDF?()
            },
            NoteExport.wordCommand(note), AgentInstructionsAction.paletteCommand(session, appearance: appearance),
            JSONFormatAction.paletteCommand(session),
            FilePrinting.paletteCommand(FilePrinting.command(session: session, host: host, themes: themes)),
            PaletteCommand(id: "modeEditor", title: String(localized: "Show Editor"), isEnabled: hasNote) {
                viewMode = .editor
            },
            PaletteCommand(
                id: "modePreview", title: String(localized: "Show Preview"), shortcut: "⌘E", isEnabled: hasNote
            ) {
                viewMode = .preview
            },
            PaletteCommand(
                id: "modeSplit", title: String(localized: "Show Side by Side"), shortcut: "⇧⌘E", isEnabled: hasNote
            ) {
                viewMode = .split
            },
            PaletteCommand(id: "settings", title: String(localized: "Settings…"), shortcut: "⌘,") {
                openSettings()
            },
        ] + themeCommands + viewCommands + trashCommands + quickActionCommands + tableCommands + [
            PaletteCommand(
                id: "lineNumbers",
                title: lineNumbers ? String(localized: "Hide Line Numbers") : String(localized: "Show Line Numbers")
            ) {
                lineNumbers.toggle()
            },
            PaletteCommand(
                id: "agentPanel",
                title: agentPanelVisible && inspectorTab == .agent
                    ? String(localized: "Hide Agent Panel") : String(localized: "Show Agent Panel"),
                shortcut: "⇧⌘A"
            ) {
                InspectorTab.agent.toggle(visible: $agentPanelVisible, current: $inspectorTab)
            },
            PaletteCommand(
                id: "lockNotes", title: String(localized: "Lock All"), shortcut: "⌘L",
                isEnabled: session.locks.state == .unlocked
            ) {
                session.lockNotes()
            },
            PaletteCommand(id: "closeVault", title: String(localized: "Close Vault")) {
                model.closeVault()
            },
        ] + PaletteCommand.dailyNotes(session) + templateCommands + [PaletteCommand.gitIgnore(session)]
    }
}

extension MainWindowView {
    /// A tag clicked in the list of tags: the search of the vault for the notes with it.
    fileprivate func showTag(_ name: String) {
        (searchSeed, overlay) = ("tag:\(name)", .search)
        follow.searchStartedFromPanel()
    }

    fileprivate func closeOverlay() {
        overlay = nil
        searchSeed = ""
    }

    /// The explanation of an error of a `tasks` block, localized (the position is added by the session).
    nonisolated static func taskQueryErrorText(_ kind: TaskQueryError.Kind) -> String {
        switch kind {
        case .malformedLine: String(localized: "expected `key: value`")
        case .unknownKey(let key): String(localized: "unknown key `\(key)`")
        case .duplicateKey(let key): String(localized: "duplicate key `\(key)`")
        case .emptyValue(let key): String(localized: "empty value of `\(key)`")
        case .invalidValue(let key): String(localized: "invalid value of `\(key)`")
        case .missingView: String(localized: "missing key `view`")
        case .missingTag: String(localized: "`view: tag` needs a `tag` key")
        }
    }
}

extension MainWindowView {
    /// Docked / hidden / layer, assembled from the remembered values and the layer flag.
    private var sidebarLayout: SidebarLayout<SidebarSection> {
        SidebarLayout(isDocked: sidebarVisible, section: sidebarSection, layerOpen: sidebarLayerOpen)
    }

    /// Applies a transition of `SidebarLayout` and stores the result. When the layer closes for a reason other
    /// than a click elsewhere, the keyboard goes back to the editor.
    func changeSidebar(restoresFocus: Bool = true, _ change: (inout SidebarLayout<SidebarSection>) -> Void) {
        var layout = sidebarLayout
        change(&layout)
        let layerClosed = sidebarLayerOpen && !layout.layerOpen
        sidebarVisible = layout.isDocked
        sidebarSection = layout.section
        sidebarLayerOpen = layout.layerOpen
        if layerClosed && restoresFocus { EditorFocus.restore() }
    }

    /// The panel shows the section that belongs to the content in the middle (#488). A content opened from the
    /// panel keeps it (`SidebarFollow`); a hidden panel stays hidden, only the section of the ribbon changes.
    fileprivate func followContent(afterClick: Bool) {
        let current = sidebarSection.area
        guard let area = follow.target(in: session, current: current, afterClick: afterClick) else { return }
        if area != current { changeSidebar(restoresFocus: false) { $0.follow(SidebarSection(area)) } }
        if area == .files { session.revealActiveFileInTree() }
    }

    /// A docked panel switches to the tree of notes, a hidden one opens its layer with it.
    fileprivate func revealFiles() { changeSidebar(restoresFocus: false) { $0.reveal(.files) } }

    /// What the menu item and ⌃⌘S see: any change of it toggles the docked state (and drops the layer).
    private var dockedBinding: Binding<Bool> {
        Binding(get: { sidebarVisible }, set: { _ in changeSidebar { $0.toggleDocked() } })
    }

    /// The floating layer of the hidden sidebar, over the note column and to the right of the ribbon.
    @ViewBuilder private var sidebarLayer: some View {
        if sidebarLayout.layerOpen {
            SidebarLayerView(
                session: session, model: model, section: sidebarSection, width: clampedSidebarWidth,
                lockFlow: $lockFlow, refactor: $refactor,
                pin: { changeSidebar { $0.pin() } },
                clickedOutside: { changeSidebar(restoresFocus: false) { $0.clickOutside() } },
                escape: { isEditing in changeSidebar { $0.escape(isEditingInside: isEditing) } },
                // The search takes the keyboard, so the layer closes without giving focus to the editor.
                openTag: { name in
                    changeSidebar(restoresFocus: false) { $0.clickOutside() }
                    showTag(name)
                }
            )
            .marksPanel(for: activity)
            .transition(.opacity)
        }
    }
}
