import EditorKit
import Foundation
import LockKit
import MarkdownKit
import OSLog
import PreviewKit
import TasksKit
import ThemeKit
import VaultKit
import ViewsKit

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Owns the preview of the window and answers what the page reports: a click on a task, a link, a double
/// click. The web view is created when the preview is shown for the first time.
@MainActor
public final class PreviewHost: PreviewControllerDelegate {
    weak var session: VaultSession?
    var linkIndex: NoteLinkIndex?
    /// Switches the window to the editor (double click in the preview).
    public var showEditor: () -> Void = {}
    /// Opens the date picker of a task with its recurrence editor at a point of the preview ("Custom…" of the menu,
    /// Mac). Set by the window, which owns the palette.
    public var editSchedule: (@MainActor (TaskScheduleRequest) -> Void)?
    /// The source line at the top of the preview after the user scrolled it (the outline follows it).
    public var onVisibleLine: ((Int) -> Void)?
    /// The (fractional) source line at the top of the preview after the user scrolled it (the editor follows it
    /// side by side).
    public var onScrollLine: ((Double) -> Void)?
    /// The user scrolled the editor to this (fractional) source line, in every mode with the editor (the outline
    /// follows it, docs/09). Set by whoever listens; ``NoteWorkspace`` forwards the events of the editor.
    public var onEditorScroll: ((Double) -> Void)? { didSet { editorScrollListenerDidChange?() } }
    /// Told when ``onEditorScroll`` is set or cleared, so that the editor reports its scroll only while someone
    /// listens (or the preview follows it): ``NoteWorkspace`` sets it.
    var editorScrollListenerDidChange: (() -> Void)?

    /// The size of the text of the preview (CSS pixels). The web view is created only when the preview is shown, so a
    /// change before that is kept and given to it when it is created.
    public var textSize: CGFloat = 15 {
        didSet { if isControllerCreated { controller.fontSize = textSize } }
    }
    private var isControllerCreated = false

    /// Strict CommonMark line breaks (Settings › Editor): off draws a single line break as `<br>`. Kept until the web
    /// view exists and used by the exporter too.
    public var strictLineBreaks = false {
        didSet {
            guard isControllerCreated, controller.environment.strictLineBreaks != strictLineBreaks else { return }
            controller.environment.strictLineBreaks = strictLineBreaks
        }
    }

    public private(set) lazy var controller: PreviewController = {
        let controller = PreviewController(vaultRoot: session?.vault.rootURL)
        controller.environment.labels = PreviewEnvironment.hostLabels()
        controller.environment.strictLineBreaks = strictLineBreaks
        controller.delegate = self
        controller.contentTopInset = ContentMetrics.topInset
        controller.fontSize = textSize
        isControllerCreated = true
        return controller
    }()

    public init() {}

    /// The note whose remote images are shown (#967, "Show"); the preview blocks them again as soon as another
    /// note is shown, and nothing is remembered.
    private var remoteImagesNote: String?

    /// Shows the remote images of the note `path`, which the preview shows now, until another note is shown.
    public func showRemoteImages(ofNote path: String) {
        remoteImagesNote = path
        controller.allowsRemoteImages = true
    }

    /// Whether the remote images of the note `path` are shown now.
    public func isShowingRemoteImages(ofNote path: String) -> Bool {
        isControllerCreated && controller.allowsRemoteImages && remoteImagesNote == path
    }

    /// The session the preview belongs to.
    public func attach(_ session: VaultSession) {
        guard self.session !== session else { return }
        self.session = session
        linkIndex = nil
        controller.vaultRoot = session.vault.rootURL
        // What the page rendered of a protected attachment does not outlive the unlocked session.
        session.locks.onLocked { [weak self] in self?.reloadProtectedResources() }
        session.locks.onUnlocked { [weak self] in self?.reloadProtectedResources() }
        session.drawingOverwritten = { [weak self] in self?.discardRenderedPage() }
        // Protected attachments (docs/16) are decrypted in memory when the page asks for them.
        installProtectedLoader()
    }

    private func installProtectedLoader() {
        controller.protectedResourceLoader = session?.protectedResourceLoader
    }

    /// The page asks for the protected attachments again (the vault was locked or unlocked).
    private func reloadProtectedResources() {
        guard isControllerCreated, hasContent else { return }
        // What was decrypted for the page goes first and synchronously: the reload below sends the document again, and
        // a refresh that still runs (or ends later) must not put the old answers back. The refreshes fill in what the
        // new state allows.
        diagramTask?.cancel()
        taskViewsTask?.cancel()
        diagramLinks = [:]
        var environment = controller.environment
        environment.embeddedNotes = [:]
        environment.diagramIncludes = nil
        environment.links = baseLinks
        controller.environment = environment
        controller.discardRenderedResources()
        // A protected diagram file is embedded from its decrypted text, which exists only in an unlocked session.
        refreshDiagramEmbeds()
        // What a PlantUML `!include` reads of a protected file depends on the same state.
        refreshTaskViews()
    }

    /// Whether the page has shown a note (so that clearing does not create the web view for nothing).
    var hasContent = false

    /// The text the page shows, to find its ```` ```tasks ```` blocks again when the index changes.
    var shownText = ""
    /// The note the page shows (the path), to resolve what it embeds and what its `!include` lines are relative to.
    var shownPath = ""
    var diagramTask: Task<Void, Never>?
    /// The link map of the vault, and the entries for the diagram files that the shown note embeds by a written path.
    var baseLinks: [String: PreviewLinkTarget] = [:]
    var diagramLinks: [String: PreviewLinkTarget] = [:]
    private var taskViewsTask: Task<Void, Never>?
    /// Where each ```` ```view ```` block of the shown note comes from, to open it in the window.
    private var viewBlockSources: [String: ViewBlockSource] = [:]

    /// The preview shows a file from outside the vault: nothing of the vault is resolved for it (images, embedded
    /// notes, links, task and view blocks), so a reference never lands on an unrelated file of the vault.
    public private(set) var isIsolated = false

    /// The same category as the page of the preview (`PreviewController`), to read the switch next to the loads.
    static let lifecycleLog = Logger(subsystem: "com.note62.PreviewKit", category: "preview-lifecycle")

    /// The page forgets what it rendered (images of the other folder). A page that was never given a document has
    /// nothing to forget: loading it again would only race the first render of the first file (issue #820).
    private func discardRenderedPage() {
        guard controller.documentRevision > 0 else { return }
        controller.discardRenderedResources()
    }

    /// Switches the isolation for the next ``show(text:path:)``. `folder` is the folder of the file the preview shows:
    /// relative images of the text are read from it (read only, nothing above it, as the vault is served), nothing else.
    public func isolate(_ on: Bool, readingFrom folder: URL? = nil) {
        if on != isIsolated || (on && controller.vaultRoot != folder) {
            // The switch to (or from) the card of a file outside the vault, without the path (issue #858).
            let hadDocument = controller.documentRevision > 0
            Self.lifecycleLog.notice(
                "isolation \(on ? "on" : "off", privacy: .public), page had a document: \(hadDocument, privacy: .public)"
            )
        }
        if on, isIsolated, controller.vaultRoot != folder {
            controller.vaultRoot = folder
            // The page keeps an image whose URL is the same: the new folder must be asked again.
            discardRenderedPage()
        }
        guard on != isIsolated else { return }
        isIsolated = on
        controller.tracesExternalOpen = on
        if on {
            diagramTask?.cancel()
            taskViewsTask?.cancel()
            linkIndex = nil
            baseLinks = [:]
            diagramLinks = [:]
            viewBlockSources = [:]
            controller.vaultRoot = folder
            discardRenderedPage()
            // A file of the vault with the same relative path must never be decrypted into the page of the card.
            controller.protectedResourceLoader = nil
            var environment = controller.environment
            environment.links = [:]
            environment.embeddedNotes = [:]
            environment.taskViews = [:]
            environment.viewBlocks = [:]
            environment.diagramIncludes = nil
            controller.environment = environment
        } else {
            controller.vaultRoot = session?.vault.rootURL
            discardRenderedPage()
            if session != nil { installProtectedLoader() }
        }
    }

    /// Shows `text` as the note `path`.
    public func show(text: String, path: String) {
        hasContent = true
        shownText = text
        // What the `!include lines of the previous note stood for says nothing about the lines of this one.
        if path != shownPath, controller.environment.diagramIncludes != nil {
            controller.environment.diagramIncludes = nil
        }
        shownPath = path
        controller.setDocument(text: text, notePath: path)
        refreshTaskViews()
        refreshDiagramEmbeds()
    }

    /// Evaluates the ```` ```tasks ```` and ```` ```view ```` blocks of the shown note over the index (again after
    /// the index, the text or the day changed). The page is rendered again only when the result differs.
    public func refreshTaskViews() {
        taskViewsTask?.cancel()
        guard hasContent, !isIsolated, let session else { return }
        let text = shownText
        let path = shownPath
        let embedded = controller.environment.embeddedNotes
        taskViewsTask = Task { [weak self] in
            let views = await session.taskBlockViews(in: text)
            let blocks = await session.viewBlocks(in: text)
            // `nil` for a text without `!include`: the page then has nothing to wait for (and nothing to render again)
            let includes = await session.diagramIncludeAnswers(text: text, path: path, embedded: embedded)
            guard let self, !Task.isCancelled else { return }
            viewBlockSources = blocks.sources
            guard
                views != controller.environment.taskViews || blocks.views != controller.environment.viewBlocks
                    || includes != controller.environment.diagramIncludes
            else { return }
            var environment = controller.environment
            environment.taskViews = views
            environment.viewBlocks = blocks.views
            environment.diagramIncludes = includes
            controller.environment = environment
        }
    }

    /// The day or the minute changed: the page marks the dates that are past (also of plain tasks, which have no
    /// block to evaluate again) and the blocks are evaluated again.
    public func refreshClock() {
        guard hasContent else { return }
        controller.refreshClock()
        refreshTaskViews()
    }

    /// Drops the text of the shown note (the vault was locked).
    public func clear() {
        guard hasContent else { return }
        hasContent = false
        shownText = ""
        shownPath = ""
        taskViewsTask?.cancel()
        diagramTask?.cancel()
        if !controller.environment.embeddedNotes.isEmpty {
            var environment = controller.environment
            environment.embeddedNotes = [:]
            diagramLinks = [:]
            environment.links = baseLinks
            controller.environment = environment
        }
        viewBlockSources = [:]
        controller.setDocument(text: "", notePath: "")
    }

    /// Hands the links of the vault, resolved from `note`, to the page.
    public func updateLinks(root: TreeItem, note: String) {
        guard !isIsolated else { return }
        let index = NoteLinkIndex(root: root)
        linkIndex = index
        var environment = controller.environment
        baseLinks = Self.links(of: session?.linkResolver(index: index), index: index, from: note)
        environment.links = baseLinks.merging(diagramLinks) { _, diagram in diagram }
        controller.environment = environment
        refreshDiagramEmbeds()
    }

    /// An exporter for the open note: its own page with the given theme and the links of the
    /// vault, whatever the window shows (the preview may not even have been opened).
    ///
    /// - Parameters:
    ///   - index: the links of the vault when the caller has them (an export of many notes); else they are collected.
    ///   - opensProtected: false gives a page of what is readable without a password, also in an unlocked session.
    public func makeExporter(
        session: VaultSession, note: String, text: String, theme: ActiveTheme, index: NoteLinkIndex? = nil,
        opensProtected: Bool = true
    ) -> PreviewExporter? {
        guard let css = theme.css else { return nil }
        var environment = PreviewEnvironment(
            labels: PreviewEnvironment.hostLabels(), strictLineBreaks: strictLineBreaks)
        let index = index ?? NoteLinkIndex(root: session.root)
        let (files, texts) = Self.embedFiles(
            in: text, from: note, index: index, vault: session.vault,
            session: opensProtected ? session.locks.currentSession : nil)
        environment.links = Self.links(of: session.linkResolver(index: index), index: index, from: note)
            .merging(files.links) { _, new in new }
        environment.embeddedNotes = texts
        // The blocks the preview shows now (a block that was never evaluated is exported as a placeholder, like
        // a ```tasks block).
        environment.viewBlocks = hasContent && opensProtected ? controller.environment.viewBlocks : [:]
        // Answered from the text that is exported, whatever the preview has shown (it may never have been opened).
        environment.diagramIncludes = session.diagramIncludeAnswersNow(
            text: text, path: note, embedded: environment.embeddedNotes, opensProtected: opensProtected)
        let exporter = PreviewExporter(
            vaultRoot: session.vault.rootURL, environment: environment,
            theme: theme.previewTheme(css: css, snippets: session.snippetCSS),
            colorScheme: theme.appearance == .dark ? .dark : .light)
        // The same authorized loading as in the window: a protected image is exported only while the preview may
        // show it (an unlocked session), a locked one gives the placeholder (PDF, print) or nothing (HTML).
        exporter.controller.protectedResourceLoader = { [weak session] path in
            guard opensProtected else { return .locked }
            guard let session else { return .failed }
            return await session.previewResource(forProtectedAttachment: path)
        }
        return exporter
    }

    /// The variables of the theme (colors, fonts, options) for the page.
    public func applyTheme(_ theme: ActiveTheme) {
        guard let css = theme.css else { return }
        controller.setTheme(
            theme.previewTheme(css: css, snippets: session?.snippetCSS, session: session),
            colorScheme: theme.appearance == .dark ? .dark : .light)
    }

    // MARK: PreviewControllerDelegate

    public func preview(_ preview: PreviewController, toggleTaskAtLine line: Int) {
        if session?.externalFile == nil { session?.openNote?.editor.toggleTask(atLine: EditorLine(line)) }
    }

    public func preview(_ preview: PreviewController, toggleTaskInNote path: String, line: Int, source: String) {
        // A refused change (the note changed since the block was drawn) leaves everything as it was; the block is
        // drawn again from the index in a moment.
        _ = try? session?.toggleTask(inNote: path, line: .disk(DiskLine(line)), source: source)
    }

    public func preview(_ preview: PreviewController, openViewBlock key: String) {
        // The key comes from the page; only a block the host evaluated itself can be opened.
        guard let session, let source = viewBlockSources[key] else { return }
        switch source {
        case .saved(let name): session.openSavedView(name)
        case .definition(let text): session.openNewView(definition: text)
        }
    }

    /// The attachment the page means by `path`: the file itself, or its protected twin (`path.n62lock`) when the
    /// page shows a protected attachment under the plain name. `nil` when there is none.
    static func attachmentPath(_ path: String, in root: TreeItem) -> String? {
        if root.item(at: path)?.kind == .attachment { return path }
        let protected = LockedAttachment.protectedName(for: path)
        return root.item(at: protected)?.kind == .attachment ? protected : nil
    }

    public func preview(_ preview: PreviewController, openNote path: String?, target: String, fragment: String) {
        guard let session else { return }
        // The page knows a diagram file under the path of its embed (see ``DiagramFile/embedPath(for:)``).
        let path = path.map { DiagramFile.filePath(fromEmbedPath: $0) ?? CSVFile.filePath(fromEmbedPath: $0) ?? $0 }
        if let path, let attachment = Self.attachmentPath(path, in: session.root) {
            openAttachment(attachment, in: session)
        } else if let path, session.root.item(at: path)?.kind == .note {
            session.reveal(path)
        } else if let note = session.openNotePath, let found = linkIndex?.resolveAttachment(target, from: note) {
            openAttachment(found.path, in: session)
        } else if let note = session.openNotePath, let found = linkIndex?.resolve(target, from: note) {
            session.reveal(found.path)
        }
    }

    public func preview(_ preview: PreviewController, openNote path: String, atLine line: Int) {
        session?.open(path, line: .disk(DiskLine(line)))
    }

    public func preview(_ preview: PreviewController, openURL url: URL) {
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return }
        #if canImport(AppKit)
        NSWorkspace.shared.open(url)
        #elseif canImport(UIKit)
        UIApplication.shared.open(url)
        #endif
    }

    /// The app decides what opening an attachment means (``VaultSession/attachmentOpener``); without it the
    /// attachment is only selected.
    private func openAttachment(_ path: String, in session: VaultSession) {
        if let opener = session.attachmentOpener { opener(path) } else { session.select(path) }
    }

    public func preview(_ preview: PreviewController, editLine line: Int) {
        // The mode change that follows must not land by the rule of ⌘E over this jump.
        let line = session?.displayedNote?.sourceLine(ofPreviewLine: line) ?? line
        jumpToEditor { $0.place(line: EditorLine(line), word: nil) }
    }

    public func preview(_ preview: PreviewController, editAt point: PreviewEditPoint) {
        if session?.displayedNote?.isCSV == true {
            // The words and columns of the table are not those of the file: only the line is known.
            let line = session?.displayedNote?.sourceLine(ofPreviewLine: point.line) ?? point.line
            jumpToEditor { $0.place(line: EditorLine(line), word: nil) }
            return
        }
        // The strip of an error in front of the source of a data file moves the lines of the preview (#832).
        let note = session?.displayedNote?.dataFile != nil ? session?.displayedNote : nil
        let fileLine = { (line: Int) in EditorLine(note?.sourceLine(ofPreviewLine: line) ?? line) }
        jumpToEditor { editor in
            editor.place(
                line: fileLine(point.line), word: point.word, occurrence: point.occurrence, offset: point.offset,
                source: point.source.map { (line: fileLine($0.line), column: $0.column) })
        }
    }

    public func preview(_ preview: PreviewController, editLines lines: ClosedRange<Int>) {
        let note = session?.displayedNote
        let range = note.map {
            $0.sourceLine(ofPreviewLine: lines.lowerBound)...$0.sourceLine(ofPreviewLine: lines.upperBound)
        }
        jumpToEditor { $0.reveal(lines: EditorLine.lines(range ?? lines)) }
    }

    /// How long the editor needs to come on screen after the mode changed: it takes the keyboard only then.
    static let landingDelay: Duration = .milliseconds(60)

    /// An explicit jump (⌥-click, "Edit Selection") is under way: the change of mode it causes must not land by the
    /// rule of ⌘E (``NoteWorkspace`` asks with ``takeExplicitJump()``).
    private var explicitJumpUntil = Date.distantPast

    /// True once after an explicit jump started: the mode change that follows it is not to be handled again.
    func takeExplicitJump() -> Bool {
        defer { explicitJumpUntil = .distantPast }
        return Date() < explicitJumpUntil
    }

    /// Shows the editor and, when it is on screen, runs `action` on the editor of the open note.
    private func jumpToEditor(_ action: @escaping @MainActor (EditorSession) -> Void) {
        explicitJumpUntil = Date().addingTimeInterval(1)
        showEditor()
        guard let editor = session?.displayedNote?.editor else { return }
        Task { [weak editor] in
            try? await Task.sleep(for: Self.landingDelay)
            if let editor { action(editor) }
        }
    }

    /// The source lines (0-based, inclusive) selected in the preview now, or nil.
    var selectedLines: ClosedRange<Int>? { isControllerCreated ? controller.selectedLines : nil }

    /// "Copy as Markdown" (⇧⌘C): the source of the selection of the preview goes to the pasteboard. Returns false
    /// when the preview has no selection (the caller then copies what the editor has selected).
    @discardableResult
    public func copySelectionAsMarkdown() -> Bool {
        #if canImport(AppKit)
        guard isControllerCreated, Self.previewHasKeyboard(in: controller.webView) else { return false }
        return controller.copySelectionAsMarkdown()
        #else
        return isControllerCreated && controller.copySelectionAsMarkdown()
        #endif
    }

    #if canImport(AppKit)
    /// The selection of the preview is what ⇧⌘C copies only while the preview is on screen and has the keyboard
    /// (a selection left in a hidden preview, or one next to an editor that is being typed in, is not meant).
    static func previewHasKeyboard(in webView: NSView) -> Bool {
        guard webView.window != nil, !webView.isHiddenOrHasHiddenAncestor else { return false }
        return isInside(webView.window?.firstResponder, webView)
    }

    /// Is `responder` the view `container` or inside it?
    static func isInside(_ responder: NSResponder?, _ container: NSView) -> Bool {
        guard let view = responder as? NSView else { return false }
        return view === container || view.isDescendant(of: container)
    }
    #endif

    /// The editor lands where the preview was (⌘E and the mode switch): see ``ViewTransition``.
    /// The line of the editor that a line of the preview shows (the strip of an error shifts the lines of a data file).
    func editorTopLine(forPreviewLine line: Double) -> Double {
        session?.displayedNote?.sourceScrollLine(ofPreviewLine: line) ?? line
    }

    /// The line of the preview that shows a line of the editor.
    func previewLine(forEditorLine line: Double) -> Double {
        session?.displayedNote?.previewScrollLine(ofSourceLine: line) ?? line
    }

    func land(from old: ViewMode, to new: ViewMode, editor: EditorSession) {
        guard !takeExplicitJump() else { return }
        let landing = ViewTransition.landing(
            from: old, to: new, previewSelection: selectedLines, caretLine: editor.caretLine.value)
        switch landing {
        case .none:
            break
        case .selectLines(var lines):
            if let note = session?.displayedNote {
                lines =
                    note.sourceLine(ofPreviewLine: lines.lowerBound)...note.sourceLine(ofPreviewLine: lines.upperBound)
            }
            Task { [weak editor] in
                try? await Task.sleep(for: Self.landingDelay)
                editor?.reveal(lines: EditorLine.lines(lines))
            }
        case .topOfPreview:
            guard isControllerCreated else { return }
            Task { [weak self, weak editor] in
                guard let line = await self?.controller.firstVisibleLine() else { return }
                try? await Task.sleep(for: Self.landingDelay)
                editor?.place(atTopLine: self?.editorTopLine(forPreviewLine: line) ?? line)
            }
        case .scrollPreview(let line):
            controller.scrollWithNextRender(toLine: previewLine(forEditorLine: line))
        }
    }

    public func preview(_ preview: PreviewController, setTask state: PreviewTaskState, of task: PreviewTaskTarget) {
        switch task {
        case .line(let line):
            if session?.externalFile == nil {
                session?.openNote?.editor.setTask(atLine: EditorLine(line), to: Self.markerState(state))
            }
        case .viewTask(let path, let line, let source):
            // Like a click on the circle: a refused change (the note changed since the block was drawn) leaves
            // everything as it was.
            guard let today = TaskDate(Date(), in: .current) else { return }
            let change = TaskChange.setState(Self.taskState(state), today: today)
            _ = try? session?.editTask(inNote: path, line: .disk(DiskLine(line)), source: source, change: change)
        }
    }

    static func markerState(_ state: PreviewTaskState) -> TaskMarkerState {
        switch state {
        case .open: .open
        case .progress: .inProgress
        case .done: .done
        case .cancelled: .cancelled
        case .postponed: .postponed
        }
    }

    static func taskState(_ state: PreviewTaskState) -> TaskState {
        switch state {
        case .open: .open
        case .progress: .inProgress
        case .done: .done
        case .cancelled: .cancelled
        case .postponed: .postponed
        }
    }

    public func preview(_ preview: PreviewController, didScrollToLine line: Double) {
        onVisibleLine?(Int(line))
        onScrollLine?(line)
    }
}

extension ActiveTheme {
    /// What the preview and the export take from the theme: the variables (`css`), the rules of the surfaces the theme
    /// colors and the `preview.css` of a user theme, which the page applies after its own stylesheet.
    @MainActor
    func previewTheme(css: String, snippets: String? = nil, session: VaultSession? = nil) -> PreviewTheme {
        var result = PreviewTheme(css: css)
        result.setSurfaceCSS(surfaceCSS)
        result.setCustomCSS(session.map { $0.previewCustomCSS(previewCSS) } ?? previewCSS)
        result.setSnippetCSS(snippets)
        return result
    }
}

extension PreviewHost {
    public func preview(_ preview: PreviewController, openTag name: String) {
        // A file outside the vault has no notes to show with its tags.
        if session?.externalFile == nil { session?.tagOpener?(name) }
    }
}

extension PreviewHost {
    /// The links by name and path, and by alias when there is a resolver of the vault.
    fileprivate static func links(
        of resolver: LinkResolver?, index: NoteLinkIndex, from note: String
    ) -> [String: PreviewLinkTarget] {
        var links: [String: PreviewLinkTarget] = [:]
        for (key, target) in resolver?.targets(from: note) ?? index.targets(from: note) {
            // A diagram file is embedded as a note whose text is its diagram (``DiagramEmbeds``).
            // A CSV file is embedded as a note whose text is its table (``CSVEmbeds``).
            let shown = DiagramEmbeds.shownPath(target.path)
            var path = target.path
            if DiagramEmbeds.isDiagram(path) {
                path = DiagramFile.embedPath(for: shown)
            } else if CSVEmbeds.isCSV(path) {
                path = CSVFile.embedPath(for: shown)
            }
            links[key] = PreviewLinkTarget(path: path, isAmbiguous: target.isAmbiguous)
        }
        return links
    }
}
