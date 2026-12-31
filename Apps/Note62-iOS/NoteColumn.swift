import EditorKit
import QuickLook
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// Last column: the open note in the editor or in the preview.
struct NoteColumn: View {
    let session: VaultSession
    let host: PreviewHost
    @Binding var mode: ViewMode
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var textSize
    @AppStorage(EditorPreferences.textSizeKey) private var noteSize = TextSize.default
    @Environment(\.themePalette) private var palette
    @Environment(NoteColumnMetrics.self) private var metrics: NoteColumnMetrics?
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var export = NoteExportModel()
    @State private var linkFailure: String?
    @Environment(NotesDialogsModel.self) private var dialogs
    /// Asked from the menu of the editor. The column asks by itself: it is also shown outside the lists
    /// (the tabs of the phone), where `itemActions` does nothing.
    @State private var completedTasks: ItemManagement.CompletedTasks?
    @State private var cleanupFailure: String?
    @Environment(SidePanelModel.self) private var panel: SidePanelModel?
    @Environment(NoteColumnRequests.self) private var requests: NoteColumnRequests?
    @Environment(\.placeName) private var placeName
    @Environment(\.phonePlace) private var phonePlace
    @Environment(\.showsBarStatus) private var showsBarStatus
    @Environment(PhoneNoteScreens.self) private var noteScreens: PhoneNoteScreens?
    @Environment(\.noteBarShowsPath) private var showsPath
    @Environment(\.noteCoveredWidth) private var coveredWidth
    /// What the path in the bar is fitted into (``NoteBarPath``).
    @State private var barWidth: CGFloat = 0
    @State private var pathWidth: CGFloat = 0
    @State private var titleWidth: CGFloat = 0
    /// The width of a button of the bar, and the text size the path grows with.
    private static let barButton: CGFloat = 52
    @ScaledMetric(relativeTo: .subheadline) private var pathScale: CGFloat = 1

    /// Side by side needs room (docs/09): the regular width of a window and a column wide enough for two halves.
    private var modes: [ViewMode] {
        NoteLayoutPolicy.availableModes(isRegularWidth: sizeClass == .regular, columnWidth: metrics?.width)
    }

    private var barItems: NoteBarItems {
        NoteBarItems(
            hasNote: session.openNote != nil, offersNoteMenu: offersNoteMenu,
            isNarrow: UIDevice.current.userInterfaceIdiom == .phone || sizeClass == .compact, modes: modes,
            shown: effectiveMode)
    }

    /// Editor, preview and side by side as flat icons: the segmented control of the system draws a plate around
    /// them (docs/09, "Flat bars").
    private var modePicker: some View {
        HStack(spacing: 0) {
            ForEach(modes) { offered in
                let isShown = offered == effectiveMode
                Button {
                    mode = offered
                } label: {
                    AppIconView(offered.symbol)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(isShown ? palette.accentText : palette.muted)
                .accessibilityLabel(Text(offered.title))
                .accessibilityAddTraits(isShown ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("View Mode"))
    }

    var body: some View {
        content
            .habitDetailDestination(session: session)
            .background(palette.background)
            .onGeometryChange(
                for: CGFloat.self,
                of: { $0.size.width },
                action: { width in
                    if metrics?.width != width { metrics?.width = width }
                    barWidth = width
                }
            )
            .background { if showsPath { barTexts } }
            .navigationTitle(barTitle)
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .dailyNoteTitleMenu(session, title: barTitle, mode: $mode)
            .toolbar {
                if showsPath && !folderPath.isEmpty, let width = shownPathWidth {
                    FlatToolbarItem(placement: .topBarLeading) {
                        pathText
                            .truncationMode(.middle)
                            .frame(width: width, alignment: .leading)
                    }
                }
                if !barItems.agentIsInMenu {
                    FlatToolbarItem(placement: .topBarTrailing) { AgentToolbarButton() }
                }
                if barItems.modeControl == .picker {
                    FlatToolbarItem(placement: .topBarTrailing) { modePicker }
                }
                if case .toggle(let target) = barItems.modeControl {
                    FlatToolbarItem(placement: .topBarTrailing) {
                        Button(
                            target == .preview ? "Show Preview" : "Edit Note",
                            icon: target == .preview ? .previewView : .edit
                        ) { mode = target }
                    }
                }
                if barItems.showsNoteMenu {
                    FlatToolbarItem(placement: .topBarTrailing) { noteMenu }
                }
            }
            // The preview keeps the text of the last note: it must not outlive the note.
            .onChange(of: session.openNote == nil, initial: true) { if session.openNote == nil { host.clear() } }
            // Going back to the list: nothing typed is lost.
            .onDisappear { session.openNote?.saveNow() }
            // The bar of the phone says the words and the state of saving of the note on screen.
            .onAppear { noteScreens?.appeared(in: phonePlace) }
            .onDisappear { noteScreens?.disappeared(from: phonePlace) }
            .modifier(CompletedTasksDialog(request: $completedTasks, delete: deleteCompletedTasks))
            .alert(
                "The change could not be made",
                isPresented: Binding(get: { cleanupFailure != nil }, set: { if !$0 { cleanupFailure = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(cleanupFailure ?? "")
            }
            // `initial`: a narrow window creates this column only after the shortcut asked it to come forward.
            .onChange(of: requests?.pending, initial: true) { answerRequest() }
            .noteExport(export)
            .alert(
                "The change could not be made",
                isPresented: Binding(get: { linkFailure != nil }, set: { if !$0 { linkFailure = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(linkFailure ?? "")
            }
            // ⌘F, ⌘G and ⇧⌘G while neither the editor nor the preview has the keyboard (they answer them themselves).
            .background { findShortcuts }
            .onChange(of: session.openNote?.conflict != nil) { _, conflict in if conflict { dismissFind() } }
            .onChange(of: effectiveMode) { old, _ in if old == .preview { host.controller.dismissFind() } }
    }

    private var findOffer: NoteFindOffer {
        guard let note = session.openNote else { return .nothing }
        return NoteFindOffer.offer(
            shown: effectiveMode, hasConflict: note.conflict != nil, canReplace: note.editor.find.canReplace)
    }

    /// The open note when a link to it can be copied.
    private var linkOffer: String? {
        session.openNotePath.flatMap { session.canCopyLink($0) ? $0 : nil }
    }

    /// The open note when it has a history to show (a locked note has none).
    private var historyOffer: String? {
        session.openNotePath.flatMap { session.offersHistory(for: $0) ? $0 : nil }
    }

    /// Whether the open note has links and an outline to show (a diagram source has none).
    private var offersLinks: Bool { session.openNote != nil && !session.showsNonNote }

    /// The open note when it can be a favorite.
    private var favoriteOffer: String? {
        session.openNotePath.flatMap { session.canFavorite($0) ? $0 : nil }
    }

    private var offersNoteMenu: Bool {
        findOffer != .nothing || linkOffer != nil || historyOffer != nil || offersLinks || favoriteOffer != nil
            || exportOffered || propertiesOffered
    }

    /// Whether the open note can be exported, printed and shared.
    private var exportOffered: Bool {
        session.openNote.map { NoteExportRules.isOffered(path: $0.path, isPlainText: $0.isPlainText) } ?? false
    }

    /// Whether the open note has properties and information to show (a diagram source or a data file has none).
    private var propertiesOffered: Bool { session.openNote?.isPlainText == false }

    /// The actions of the open note.
    private var noteMenu: some View {
        Menu {
            if barItems.agentIsInMenu, let panel {
                Button {
                    panel.toggle(.agent)
                } label: {
                    Label("Agent", icon: .agent)
                }
                Divider()
            }
            Button {
                find()
            } label: {
                Label("Find in Note…", icon: .search)
            }
            if findOffer == .searchAndReplace {
                Button {
                    find(replace: true)
                } label: {
                    Label("Find and Replace…", icon: .edit)
                }
            }
            if offersLinks {
                Button {
                    panel?.show(.outline)
                } label: {
                    Label("Links and Outline…", icon: .outline)
                }
            }
            if let editor = templateTarget, !session.templates.isEmpty {
                Menu {
                    ForEach(session.templates) { template in
                        Button(template.name) { editor.insertTemplate(template.path) }
                    }
                } label: {
                    Label("Insert Template", icon: .noteAdd)
                }
            }
            if let path = favoriteOffer { favoriteButton(path) }
            if let path = session.openNotePath, session.canSaveAsTemplate(path) {
                Button {
                    dialogs.newItem = session.saveAsTemplateModel(for: path)
                } label: {
                    Label("Save as Template…", icon: .noteAdd)
                }
            }
            if propertiesOffered {
                Button {
                    panel?.show(.properties)
                } label: {
                    Label("Properties and Information…", icon: .info)
                }
            }
            if let path = linkOffer {
                Button {
                    Task { linkFailure = await copyNoteLink(path, in: session) }
                } label: {
                    Label("Copy Link", icon: .link)
                }
            }
            if let path = historyOffer {
                Button {
                    dialogs.historyPath = path
                } label: {
                    Label("Version History…", icon: .history)
                }
            }
            if exportOffered {
                Divider()
                NoteExportItems(run: runExport)
                    .disabled(export.isBusy)
            }
        } label: {
            Label("Note Actions", icon: .more).labelStyle(.iconOnly)
        }
    }

    /// The editor "Insert Template" writes into: an unprotected Markdown note that is shown for editing.
    private var templateTarget: EditorSession? {
        guard effectiveMode != .preview, session.canPickAttachment else { return nil }
        return session.openNote?.editor
    }

    private func runExport(_ action: NoteExportAction) {
        export.run(
            action, session: session, host: host, surface: appearance.surface(colorScheme, contrast),
            printing: appearance.printing())
    }

    /// Does what a shortcut of the hardware keyboard asked of the note column.
    private func answerRequest() {
        guard let request = requests?.pending else { return }
        requests?.pending = nil
        switch request {
        case .print where exportOffered && !export.isBusy: runExport(.print)
        default: break
        }
    }

    private func favoriteButton(_ path: String) -> some View {
        let favorite = session.isFavorite(path)
        return Button {
            session.toggleFavorite(path)
        } label: {
            Label(
                favorite ? "Remove from Favorites" : "Add to Favorites",
                icon: favorite ? .favoriteFilled : .favorite)
        }
        .disabled(!session.canChangeFavorites)
    }

    @ViewBuilder private var findShortcuts: some View {
        if findOffer != .nothing {
            Group {
                Button("Find in Note…") { find() }.keyboardShortcut("f", modifiers: .command)
                if effectiveMode != .preview {
                    Button("Find Next") { session.openNote?.editor.findAgain(forward: true) }
                        .keyboardShortcut("g", modifiers: .command)
                    Button("Find Previous") { session.openNote?.editor.findAgain(forward: false) }
                        .keyboardShortcut("g", modifiers: [.command, .shift])
                }
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    private func find(replace: Bool = false) {
        if effectiveMode == .preview {
            host.controller.presentFind()
        } else {
            session.openNote?.editor.presentFindPanel(replace: replace)
        }
    }

    private func dismissFind() {
        session.openNote?.editor.dismissFindPanel()
        if effectiveMode != .editor { host.controller.dismissFind() }
    }

    private var folderPath: String { NoteFolderPath.text(ofNoteAt: session.openNotePath) }

    private var pathText: some View {
        Text(verbatim: folderPath)
            .font(.subheadline)
            .foregroundStyle(palette.muted)
            .lineLimit(1)
            // The bar does not grow further.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// The path and the title at their full widths, measured out of sight.
    private var barTexts: some View {
        ZStack {
            pathText
                .fixedSize()
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }, action: { pathWidth = $0 })
            Text(verbatim: barTitle)
                .font(.headline)
                .lineLimit(1)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .fixedSize()
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }, action: { titleWidth = $0 })
        }
        .hidden()
        .accessibilityHidden(true)
    }

    /// The buttons at the right of the bar.
    private var trailingWidth: CGFloat {
        let items = barItems
        var trailing: CGFloat = 0
        if !items.agentIsInMenu { trailing += Self.barButton }
        if items.modeControl == .picker { trailing += CGFloat(modes.count) * 44 + 8 }
        if case .toggle = items.modeControl { trailing += Self.barButton }
        if items.showsNoteMenu { trailing += Self.barButton }
        return trailing
    }

    /// The title, short enough for the buttons beside it to stay in the bar (#1420).
    private var barTitle: String {
        let room = NoteBarPath.titleRoom(width: barWidth, leading: Self.barButton, trailing: trailingWidth)
        // The font of the title of the bar, which grows with the text of the system up to a limit.
        let size = min(UIApplication.shared.preferredContentSizeCategory, .extraExtraExtraLarge)
        let font = UIFont.preferredFont(
            forTextStyle: .headline, compatibleWith: UITraitCollection(preferredContentSizeCategory: size))
        return NoteBarPath.shortened(placeName ?? title, room: room) {
            ($0 as NSString).size(withAttributes: [.font: font]).width
        }
    }

    private var shownPathWidth: CGFloat? {
        // The button that hides the column is there only beside it, but its room is kept: it is never wrong to.
        let bar = NoteBarPath.Bar(
            width: barWidth, leading: Self.barButton, title: titleWidth, trailing: trailingWidth,
            textScale: min(pathScale, 1.4))
        return NoteBarPath.width(bar, path: pathWidth.rounded(.up)).map { CGFloat($0) }
    }

    private var title: String {
        guard let path = session.openNotePath else { return "" }
        return session.root.item(at: path)?.displayName ?? VaultPath.name(of: path)
    }

    @ViewBuilder private var content: some View {
        if let note = session.openNote {
            VStack(spacing: 0) {
                NoteWorkspace(
                    session: session, note: note, mode: effectiveMode, host: host,
                    minimumSplitWidth: NoteLayoutPolicy.minimumSplitWidth
                ) { theme in
                    EditorConfiguration(
                        theme: theme.theme, fontSize: SystemTextSize.editorPoints(for: textSize, textSize: noteSize),
                        lineWidth: sizeClass == .regular ? 72 : nil, accent: theme.accent,
                        contextMenu: { editorContextMenu() }
                    ).editing(note)
                }
                .onChange(of: SystemTextSize.previewPixels(for: textSize, textSize: noteSize), initial: true) {
                    host.textSize = $1
                }
                .id(note.path)
                if !showsBarStatus { SaveStatusFooter(status: note.status) }
            }
        } else {
            switch session.note {
            case .none, .loaded:
                ContentUnavailableView(
                    "No note selected",
                    icon: .note,
                    description: Text("Pick a note in the list.")
                )
                .padding(.leading, coveredWidth)
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .locked(let path):
                LockedNoteScreen(session: session, path: path)
                    // The panel opens the journal of its own note.
                    .id(path)
            case .failed(let path, let failure):
                FailedNoteView(session: session, path: path, failure: failure)
            }
        }
    }

    /// What the app adds to the menu of the editor, made when the menu opens: "Delete Completed and Cancelled
    /// Tasks…" (docs/07), disabled without such a task, as on the Mac.
    private func editorContextMenu() -> EditorContextMenu? {
        guard let path = session.openNotePath, let count = session.completedTaskCount(inNote: path) else {
            return nil
        }
        let delete = EditorMenuItem(
            title: String(localized: "Delete Completed and Cancelled Tasks…"), isEnabled: count > 0
        ) {
            completedTasks = ItemManagement.CompletedTasks(path: path, count: count)
        }
        return EditorContextMenu(title: "", items: [], noteItems: [delete])
    }

    private func deleteCompletedTasks(_ path: String) {
        Task {
            do { try await session.deleteCompletedTasks(inNote: path) } catch {
                cleanupFailure = ItemText.message(.other(error.localizedDescription))
            }
        }
    }

    private var effectiveMode: ViewMode {
        NoteLayoutPolicy.shown(mode, isRegularWidth: sizeClass == .regular, columnWidth: metrics?.width)
    }

}

/// Why the note cannot be shown; a file the editor cannot read can still be looked at in Quick Look.
private struct FailedNoteView: View {
    let session: VaultSession
    let path: String
    let failure: NoteFailure
    @State private var preview: URL?

    var body: some View {
        ContentUnavailableView {
            Label("The note cannot be shown", icon: .alert)
        } description: {
            Text(NoteFailureText.message(failure))
        } actions: {
            if session.offersViewer(for: failure, at: path) {
                Button("Open in Quick Look") {
                    if case .file(let url) = session.attachmentOpening(for: path) { preview = url }
                }
            }
        }
        .quickLookPreview($preview)
    }
}

/// The footer of the note (docs/09): whether everything is written to the disk.
private struct SaveStatusFooter: View {
    let status: SaveStatus
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack {
            Spacer()
            switch status {
            case .saved:
                Text("Saved").foregroundStyle(palette.muted)
            case .unsaved, .saving:
                Text("Saving…").foregroundStyle(palette.muted)
            case .failed:
                Label("Not saved", icon: .alert).foregroundStyle(.stateDanger)
            }
        }
        .font(.caption)
        .padding(.horizontal, 16)
        .frame(minHeight: 26)
        .overlay(alignment: .top) { Rectangle().fill(palette.border).frame(height: 1 / 3) }
        .background(palette.background)
    }
}

/// A shortcut of the hardware keyboard that only the note column can answer (it has the sheets).
@MainActor
@Observable
final class NoteColumnRequests {
    var pending: TabletShortcut?
}

/// The width of the note column, measured by the column and read by the window: it decides whether "side by side"
/// is offered and whether its shortcut works (`NoteLayoutPolicy`).
@MainActor
@Observable
final class NoteColumnMetrics {
    var width: CGFloat?
}
