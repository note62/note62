import EditorKit
import IconKit
import IconKitUI
import IndexKit
import Observation
import SharedUI
import SwiftUI
import ThemeKit

/// What the window under the icon was opened with (issue #1303); `MenuBarController` fills it.
@MainActor @Observable
final class MenuWindowState {
    var layout = MenuWindow.layout(for: .click, enabled: MenuWindow.enabledParts())
    /// The vault of the window; `nil` until it is open, and without a vault.
    var session: VaultSession?
    /// Changes when the caret is asked into the field of a new task; `nil` when the window was opened elsewhere.
    var taskFocusRequest: Int?
    /// The search of this window, once its vault is open.
    var search: MenuWindowSearchModel?
    /// Changes when the caret is asked into the field of the search of an open window.
    var searchFocusRequest = 0
    /// The height the screen leaves for the window, and how much of the list of tasks is shown.
    var maxHeight: CGFloat = 800
    var listHeight: CGFloat = 0
    var contentHeight: CGFloat = 0
    /// How much of the lists of notes is shown.
    var filesHeight: CGFloat = 0

    /// How high the list of tasks may be: what the screen leaves after the rest of the window.
    var listLimit: CGFloat { max(60, maxHeight - (contentHeight - listHeight)) }
    /// How high the lists of notes may be: they scroll when the screen has no room for them and a row of tasks.
    var filesLimit: CGFloat { max(90, maxHeight - (contentHeight - listHeight - filesHeight) - 60) }
}

extension EnvironmentValues {
    /// The palette of the boxes of the window under the icon (`MenuWindowPalettes.box`).
    @Entry var menuBox = ChromePalette.fallback
}

/// What the window under the icon asks the app to do.
struct MenuWindowActions {
    var newNote: () -> Void
    var openApp: () -> Void
    var openSettings: () -> Void
    var openFile: (String) -> Void
    var openNoteInApp: () -> Void
    /// Shows the note a new task went to.
    var openTaskNote: (String, VaultSession) -> Void
    /// Shows a task in its note, or what a link in its text points to.
    var openTask: (TaskViewRow, EditorLink?, VaultSession) -> Void
    var showTodayTasks: (VaultSession) -> Void
    /// Shows a list of notes in the sidebar of the app.
    var showList: (MenuWindow.ListSection, VaultSession) -> Void
    var close: () -> Void

    /// Opens what the link `part` of the text of `row` points to. The window would stay over it, so it closes.
    func openLink(_ part: TaskTextPart, of row: TaskViewRow, in session: VaultSession) {
        if let url = part.url {
            close()
            NSWorkspace.shared.open(url)
        } else if let link = part.link {
            openTask(row, link, session)
        }
    }
}

/// The window under the icon in the menu bar: the header, the note, the tasks and the favorite and recent notes (docs/09,
/// "Ikona v menubaru"). The rules are in `SharedUI` (`MenuWindow`).
struct MenuWindowView: View {
    let state: MenuWindowState
    let desk: CaptureDeskModel
    let actions: MenuWindowActions
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    static let width: CGFloat = 500

    private var active: ActiveTheme { appearance.active(colorScheme, contrast) }
    private var palettes: MenuWindowPalettes { MenuWindowPalettes(active) }
    private var chrome: ChromePalette { palettes.window }

    /// The note and the tasks. The results of a search take this place while something is typed (issue #1303).
    @ViewBuilder private var noteAndTasks: some View {
        if state.layout.parts.contains(.note) {
            ThinDivider(color: chrome.menuWindowDivider)
            MenuWindowNote(desk: desk, session: state.session, active: active, actions: actions)
        }
        if let session = state.session, state.layout.parts.contains(.tasks) {
            ThinDivider(color: chrome.menuWindowDivider)
            MenuWindowTasks(session: session, desk: desk, state: state, actions: actions)
                .id(session.vault.id)
        } else if state.layout.parts.contains(.tasks), !state.layout.parts.contains(.note), hasNoVault {
            // The note part says it otherwise.
            ThinDivider(color: chrome.menuWindowDivider)
            Text("Open a vault in Note62 first.").chromeFont(13).foregroundStyle(chrome.muted)
                .frame(maxWidth: .infinity).padding(24)
        }
    }

    private var hasNoVault: Bool {
        if case .noVault = desk.state { true } else { false }
    }

    var body: some View {
        VStack(spacing: 0) {
            MenuWindowHeader(session: state.session, actions: actions)
            // The results of a search stand in place of what is in here.
            MenuWindowSearchArea(
                state: state, desk: desk, open: actions.openFile,
                openLink: { part, row in
                    if let session = state.session { actions.openLink(part, of: row, in: session) }
                },
                close: actions.close,
                content: { noteAndTasks })
            if let session = state.session {
                MenuWindowFiles(session: session, state: state, actions: actions)
                    .id(session.vault.id)
            }
        }
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        // The window looks like the left panel, with its gradient from the top to the bottom (#1331).
        .background(palettes.fill.style)
        .background {
            // ⌘Q has no button in the window; the app is not active, so its menu does not get the keys.
            Button("") { NSApp.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
                .opacity(0).accessibilityHidden(true)
        }
        .environment(\.chrome, chrome)
        .environment(\.menuBox, palettes.box)
        .preferredColorScheme(appearance.preferredColorScheme)
        .appIconLines(of: active, contrast)
        .tint(chrome.accent)
        .onExitCommand(perform: actions.close)
    }
}

/// "Note62", the state of the synchronization and the four actions.
private struct MenuWindowHeader: View {
    let session: VaultSession?
    let actions: MenuWindowActions
    @Environment(\.chrome) private var chrome

    var body: some View {
        let sync = session?.menuWindowSyncState
        HStack(spacing: 8) {
            Text(verbatim: "Note62").chromeFont(15, .bold).foregroundStyle(chrome.text)
            if let sync {
                Text(Self.title(sync)).chromeFont(12).foregroundStyle(chrome.muted).lineLimit(1)
            }
            Spacer(minLength: 8)
            if sync != nil {
                AppIconButton(.sync, label: "Synchronize Now") {
                    Task { await session?.sync?.syncNow() }
                }
            }
            AppIconButton(.newNote, label: "New Note", action: actions.newNote)
                .keyboardShortcut("n", modifiers: .command)
            AppIconButton(.settings, label: "Settings", action: actions.openSettings)
                .keyboardShortcut(",", modifiers: .command)
            AppIconButton(.openWindow, label: "Open Note62", action: actions.openApp)
        }
        .padding(.leading, 16).padding(.trailing, 10)
        .padding(.vertical, 8)
    }

    private static func title(_ state: MenuWindowSyncState) -> LocalizedStringKey {
        switch state {
        case .synchronized: "Synchronized"
        case .synchronizing: "Synchronizing…"
        case .failed: SyncIndicator.error.headline
        case .conflicts: SyncIndicator.conflicts.headline
        case .incomplete: SyncIndicator.incomplete.headline
        }
    }
}

/// The editor of the quick note or of today's note in a box, under its heading with the state of saving.
private struct MenuWindowNote: View {
    let desk: CaptureDeskModel
    let session: VaultSession?
    let active: ActiveTheme
    let actions: MenuWindowActions
    @AppStorage(EditorSetting.fontSizeKey) private var fontSize = TextSize.default
    @AppStorage(CaptureDesk.targetKey) private var targetName = CaptureDesk.Target.capture.rawValue
    @Environment(\.chrome) private var chrome
    @Environment(\.menuBox) private var box

    private static let editorHeight: CGFloat = 160

    private var title: LocalizedStringKey {
        let daily = targetName == CaptureDesk.Target.dailyNote.rawValue && session?.dailyNotesEnabled == true
        return daily ? "Today's Note" : "Quick Note"
    }

    private var note: OpenNote? {
        if case .ready(let note) = desk.state { note } else { nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading
            content
                .environment(\.chrome, box)
                .frame(height: Self.editorHeight)
                .frame(maxWidth: .infinity)
                .background(box.areaBackground)
                .clipShape(box.rect(8))
        }
        .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 14)
    }

    private var heading: some View {
        HStack(spacing: 8) {
            Text(title).textCase(.uppercase).chromeFont(11.5, .semibold).foregroundStyle(chrome.menuWindowHeading)
                .accessibilityAddTraits(.isHeader)
            if let note { saveState(note.status) }
            Spacer()
            if let note, CaptureDesk.canShare(note.text) {
                // `ShareLink` is no `Button`, so it gets the frame of `AppIconButton` by hand.
                ShareLink(item: note.text) {
                    AppIconView(.share, size: 15.5)
                        .foregroundStyle(chrome.muted)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Share")
                .accessibilityLabel(Text("Share"))
            }
            AppIconButton(.openWindow, label: "Open in Note62", action: actions.openNoteInApp)
        }
        .frame(height: 28)
    }

    @ViewBuilder private func saveState(_ status: SaveStatus) -> some View {
        switch status {
        case .saved: Text("Saved").chromeFont(12).foregroundStyle(chrome.muted)
        case .unsaved, .saving: Text("Saving…").chromeFont(12).foregroundStyle(chrome.muted)
        case .failed(let message):
            Text("Not saved").chromeFont(12).foregroundStyle(chrome.dangerText).help(Text(verbatim: message))
        }
    }

    @ViewBuilder private var content: some View {
        switch desk.state {
        case .loading:
            ProgressView().frame(maxHeight: .infinity)
        case .ready(let note):
            EditorView(
                session: note.editor,
                configuration: EditorConfiguration(
                    theme: active.theme, fontSize: CGFloat(TextSize.clamped(fontSize)) + 2, lineWidth: nil,
                    accent: active.accent, horizontalMargin: 12, verticalMargin: 10,
                    background: MenuWindowPalettes(active).boxRGBA)
            )
            // Same choice as in the main editor: saving is paused until the user settles the conflict.
            .alert(
                "The note changed on disk",
                isPresented: Binding(get: { note.conflict != nil }, set: { _ in })
            ) {
                Button("Keep My Version", role: .cancel) { note.resolveConflict(.keepLocal) }
                Button("Load from Disk", role: .destructive) { note.resolveConflict(.useDisk) }
            } message: {
                Text("The file was changed by another app while you had unsaved changes here.")
            }
        case .noVault:
            message(String(localized: "Open a vault in Note62 first."))
        case .locked:
            message(String(localized: "The note is protected, so nothing is written to it from here."))
        case .failed(let text):
            message(text.isEmpty ? String(localized: "The note could not be read.") : text)
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).chromeFont(13).foregroundStyle(box.muted).multilineTextAlignment(.center).padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// "Favorites" and, below a line, "Recent"; a list without notes is left out.
private struct MenuWindowFiles: View {
    let session: VaultSession
    let state: MenuWindowState
    let actions: MenuWindowActions
    @State private var favorites: [MenuWindowFile] = []
    /// The rows of "Recent", which stay where they are while the pointer moves over the lists.
    @State private var recent = RecentNotesList()
    @State private var pointerMoved: Date?
    @State private var naturalHeight: CGFloat = 0
    @AppStorage(VaultSession.favoritesSortKey) private var favoritesSort = ""
    @Environment(\.chrome) private var chrome

    /// How long a resting pointer still holds the rows, as in the sidebar.
    private static let pointerRest = Duration.seconds(2)

    private struct RecentKey: Equatable {
        let revision: Int
        let state: IndexState
    }

    var body: some View {
        let parts = state.layout.parts
        let favorites = parts.contains(.favorites) ? favorites : []
        let recents = parts.contains(.recents) ? session.menuWindowRecents(recent.rows ?? []) : []
        VStack(spacing: 0) {
            if !favorites.isEmpty || !recents.isEmpty {
                ThinDivider(color: chrome.menuWindowDivider)
                // Scrolls when the window does not fit on the screen.
                ScrollView {
                    VStack(spacing: 0) {
                        if !favorites.isEmpty { list(.favorites, "Favorites", favorites) }
                        if !favorites.isEmpty, !recents.isEmpty { ThinDivider(color: chrome.menuWindowDivider) }
                        if !recents.isEmpty { list(.recent, "Recent", recents) }
                    }
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { naturalHeight = $0 }
                }
                .frame(height: min(naturalHeight, state.filesLimit))
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { state.filesHeight = $0 }
                .onDisappear { state.filesHeight = 0 }
            }
        }
        // Another favorite, another order of them, or a changed file in the order by the last change.
        .task(id: session.menuWindowFavoritesKey(sort: favoritesSort)) {
            await session.refreshFavorites()
            self.favorites = await session.menuWindowFavorites()
        }
        .task(id: RecentKey(revision: session.indexRevision, state: session.indexState)) {
            recent.update(await session.recentlyEditedNotes())
        }
        .onContinuousHover { phase in
            if case .active = phase { pointerMoved = Date() } else { pointerMoved = nil }
        }
        .task(id: pointerMoved) {
            guard pointerMoved != nil else { return recent.hold(false) }
            recent.hold(true)
            do { try await Task.sleep(for: Self.pointerRest) } catch { return }
            recent.hold(false)
        }
    }

    private func list(
        _ section: MenuWindow.ListSection, _ title: LocalizedStringKey, _ files: [MenuWindowFile]
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(title).textCase(.uppercase)
                    .chromeFont(11.5, .semibold).foregroundStyle(chrome.menuWindowHeading)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                AppIconButton(
                    section == .favorites ? .favorite : .history,
                    label: section == .favorites ? "Show Favorites" : "Show Recent Notes"
                ) {
                    actions.showList(section, session)
                }
            }
            .frame(height: 28)
            ForEach(files) { file in
                Button {
                    actions.openFile(file.path)
                } label: {
                    Text(verbatim: file.name).chromeFont(13).foregroundStyle(chrome.text)
                        .lineLimit(1).truncationMode(.tail)
                        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text(verbatim: file.name))
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 8)
    }
}
