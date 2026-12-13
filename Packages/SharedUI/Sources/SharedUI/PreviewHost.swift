import Foundation
import LockKit
import MarkdownKit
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
    private weak var session: VaultSession?
    private var linkIndex: NoteLinkIndex?
    /// Switches the window to the editor (double click in the preview).
    public var showEditor: () -> Void = {}
    /// The source line at the top of the preview after the user scrolled it (the outline follows it).
    public var onVisibleLine: ((Int) -> Void)?
    /// The (fractional) source line at the top of the preview after the user scrolled it (the editor follows it
    /// side by side).
    public var onScrollLine: ((Double) -> Void)?
    /// The user scrolled the editor to this (fractional) source line, in every mode with the editor (the outline
    /// follows it, docs/09). Set by whoever listens; ``NoteWorkspace`` forwards the events of the editor.
    public var onEditorScroll: ((Double) -> Void)? {
        didSet { editorScrollListenerDidChange?() }
    }
    /// Told when ``onEditorScroll`` is set or cleared, so that the editor reports its scroll only while someone
    /// listens (or the preview follows it): ``NoteWorkspace`` sets it.
    var editorScrollListenerDidChange: (() -> Void)?

    /// The size of the text of the preview (CSS pixels). The web view is created only when the preview is shown, so a
    /// change before that is kept and given to it when it is created.
    public var textSize: CGFloat = 15 {
        didSet { if isControllerCreated { controller.fontSize = textSize } }
    }
    private var isControllerCreated = false

    public private(set) lazy var controller: PreviewController = {
        let controller = PreviewController(vaultRoot: session?.vault.rootURL)
        controller.delegate = self
        controller.contentTopInset = ContentMetrics.topInset
        controller.fontSize = textSize
        isControllerCreated = true
        return controller
    }()

    public init() {}

    /// The session the preview belongs to.
    public func attach(_ session: VaultSession) {
        guard self.session !== session else { return }
        self.session = session
        linkIndex = nil
        controller.vaultRoot = session.vault.rootURL
        // What the page rendered of a protected attachment does not outlive the unlocked session.
        session.locks.onLocked { [weak self] in self?.reloadProtectedResources() }
        session.locks.onUnlocked { [weak self] in self?.reloadProtectedResources() }
        // Protected attachments (docs/16) are decrypted in memory when the page asks for them.
        controller.protectedResourceLoader = { [weak session] path in
            guard let session else { return .failed }
            return await session.previewResource(forProtectedAttachment: path)
        }
    }

    /// The page asks for the protected attachments again (the vault was locked or unlocked).
    private func reloadProtectedResources() {
        guard isControllerCreated, hasContent else { return }
        controller.discardRenderedResources()
    }

    /// Whether the page has shown a note (so that clearing does not create the web view for nothing).
    private var hasContent = false

    /// The text the page shows, to find its ```` ```tasks ```` blocks again when the index changes.
    private var shownText = ""
    private var taskViewsTask: Task<Void, Never>?
    /// Where each ```` ```view ```` block of the shown note comes from, to open it in the window.
    private var viewBlockSources: [String: ViewBlockSource] = [:]

    /// Shows `text` as the note `path`.
    public func show(text: String, path: String) {
        hasContent = true
        shownText = text
        controller.setDocument(text: text, notePath: path)
        refreshTaskViews()
    }

    /// Evaluates the ```` ```tasks ```` and ```` ```view ```` blocks of the shown note over the index (again after
    /// the index, the text or the day changed). The page is rendered again only when the result differs.
    public func refreshTaskViews() {
        taskViewsTask?.cancel()
        guard hasContent, let session else { return }
        let text = shownText
        taskViewsTask = Task { [weak self] in
            let views = await session.taskBlockViews(in: text)
            let blocks = await session.viewBlocks(in: text)
            guard let self, !Task.isCancelled else { return }
            viewBlockSources = blocks.sources
            guard views != controller.environment.taskViews || blocks.views != controller.environment.viewBlocks
            else { return }
            var environment = controller.environment
            environment.taskViews = views
            environment.viewBlocks = blocks.views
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
        taskViewsTask?.cancel()
        viewBlockSources = [:]
        controller.setDocument(text: "", notePath: "")
    }

    /// Hands the links of the vault, resolved from `note`, to the page.
    public func updateLinks(root: TreeItem, note: String) {
        let index = NoteLinkIndex(root: root)
        linkIndex = index
        var environment = controller.environment
        environment.links = Self.links(of: index, from: note)
        controller.environment = environment
    }

    private static func links(of index: NoteLinkIndex, from note: String) -> [String: PreviewLinkTarget] {
        var links: [String: PreviewLinkTarget] = [:]
        for (key, target) in index.targets(from: note) {
            links[key] = PreviewLinkTarget(path: target.path, isAmbiguous: target.isAmbiguous)
        }
        return links
    }

    /// An exporter for the open note: its own page with the given theme and the links of the
    /// vault, whatever the window shows (the preview may not even have been opened).
    public func makeExporter(session: VaultSession, note: String, theme: ActiveTheme) -> PreviewExporter? {
        guard let css = theme.css else { return nil }
        var environment = PreviewEnvironment()
        environment.links = Self.links(of: NoteLinkIndex(root: session.root), from: note)
        // The blocks the preview shows now (a block that was never evaluated is exported as a placeholder, like
        // a ```tasks block).
        environment.viewBlocks = hasContent ? controller.environment.viewBlocks : [:]
        let exporter = PreviewExporter(
            vaultRoot: session.vault.rootURL, environment: environment, theme: PreviewTheme(css: css),
            colorScheme: theme.appearance == .dark ? .dark : .light)
        // The same authorized loading as in the window: a protected image is exported only while the preview may
        // show it (an unlocked session), a locked one gives the placeholder (PDF, print) or nothing (HTML).
        exporter.controller.protectedResourceLoader = { [weak session] path in
            guard let session else { return .failed }
            return await session.previewResource(forProtectedAttachment: path)
        }
        return exporter
    }

    /// The variables of the theme (colors, fonts, options) for the page.
    public func applyTheme(_ theme: ActiveTheme) {
        guard let css = theme.css else { return }
        controller.setTheme(PreviewTheme(css: css), colorScheme: theme.appearance == .dark ? .dark : .light)
    }

    // MARK: PreviewControllerDelegate

    public func preview(_ preview: PreviewController, toggleTaskAtLine line: Int) {
        session?.openNote?.editor.toggleTask(atLine: line)
    }

    public func preview(_ preview: PreviewController, toggleTaskInNote path: String, line: Int, source: String) {
        // A refused change (the note changed since the block was drawn) leaves everything as it was; the block is
        // drawn again from the index in a moment.
        _ = try? session?.toggleTask(inNote: path, line: line, source: source)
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
        session?.open(path, line: line)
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
        showEditor()
        session?.openNote?.editor.reveal(line: line)
    }

    public func preview(_ preview: PreviewController, setTask state: PreviewTaskState, of task: PreviewTaskTarget) {
        switch task {
        case .line(let line):
            session?.openNote?.editor.setTask(atLine: line, to: Self.markerState(state))
        case .viewTask(let path, let line, let source):
            // Like a click on the circle: a refused change (the note changed since the block was drawn) leaves
            // everything as it was.
            guard let today = TaskDate(Date(), in: .current) else { return }
            let change = TaskChange.setState(Self.taskState(state), today: today)
            _ = try? session?.editTask(inNote: path, line: line, source: source, change: change)
        }
    }

    static func markerState(_ state: PreviewTaskState) -> TaskMarkerState {
        switch state {
        case .open: .open
        case .progress: .inProgress
        case .done: .done
        case .cancelled: .cancelled
        }
    }

    static func taskState(_ state: PreviewTaskState) -> TaskState {
        switch state {
        case .open: .open
        case .progress: .inProgress
        case .done: .done
        case .cancelled: .cancelled
        }
    }

    public func preview(_ preview: PreviewController, didScrollToLine line: Double) {
        onVisibleLine?(Int(line))
        onScrollLine?(line)
    }
}
