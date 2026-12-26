import Foundation
import IndexKit
import Observation
import VaultKit

/// Why a link `note62://open?…` did not open a note (docs/10). The window of the app shows it as an alert; nothing
/// else is opened.
public enum NoteLinkFailure: Error, Equatable, Identifiable, Sendable {
    /// The text is not a valid open link (wrong host, missing or unsafe parameters).
    case invalidLink
    /// The vault is open but no note in it has this stable ID (the `id` key, docs/02): nothing is looked up by a
    /// path or a title (#1030).
    case noteNotFound(vault: String, noteID: String)
    /// No open or remembered vault here has the ID of the link (#1026): nothing is looked up any other way. The
    /// alert names no vault.
    case vaultNotKnownYet

    public var id: String {
        switch self {
        case .invalidLink: "invalid"
        case .noteNotFound(let vault, let noteID): "note:\(vault):\(noteID)"
        case .vaultNotKnownYet: "not-known-yet"
        }
    }
}

/// Texts of ``NoteLinkFailure``, from the string catalog of the app.
public enum NoteLinkFailureText {
    public static var title: String { String(localized: "Cannot open the link") }

    public static func message(_ failure: NoteLinkFailure) -> String {
        switch failure {
        case .invalidLink:
            String(localized: "This link to a note is not valid.")
        case .noteNotFound(let vault, let noteID):
            String(localized: "There is no note with the ID “\(noteID)” in the vault “\(vault)”.")
        case .vaultNotKnownYet:
            String(
                localized:
                    "Note62 does not know the vault of this link yet. Sync the vault on this device first and try the link again."
            )
        }
    }
}

/// Opens the notes that links `note62://open?vault=…&note=…` point to (docs/10): finds the vault by its ID among the
/// vaults the windows have open and the remembered ones, finds the note by its stable ID in the index of the vault and
/// opens it the way a click in the tree does. Of notes that share the ID, the one whose path sorts first opens.
///
/// The links of items of the app icon menu (``HomeScreenAction/link``) wait in the same way and are handed to
/// ``performAction``.
///
/// Windows report themselves with ``register(_:)`` once they have restored their vault, so a link that starts the
/// app waits for that. Of the rest only the host `open` is acted on; the other `note62://` URLs (the preview of the app uses
/// `app` and `vault` inside its web view) are ignored.
@MainActor
public final class NoteLinkOpener {
    public static let shared = NoteLinkOpener()

    struct Window {
        weak var model: AppModel?
    }

    var windows: [Window] = []
    weak var lastActive: AppModel?
    private var queue: [URL] = []
    /// Items of the app icon menu asked for from inside the app (a button of a widget), waiting like a link.
    private var actionQueue: [HomeScreenAction] = []
    /// Files that Finder opened (`openFile(_:)`), waiting for a window with its vault restored.
    var fileQueue: [URL] = []
    /// Theme packages from Finder, waiting for a window.
    var themeQueue: [URL] = []
    private var isDraining = false
    /// Called after a link was handled, so the host can bring the app to the front.
    public var didHandle: @MainActor () -> Void = {}
    /// Called with the window that shows what a link led to (the note or the message), for a host with several
    /// windows on screen to bring it to the front.
    public var didShow: @MainActor (AppModel) -> Void = { _ in }
    /// Carries out an item of the app icon menu that a link asked for (`note62://new-task`, `note62://scan`) in the
    /// window that takes it. Without it (the Mac) such links are ignored.
    public var performAction: (@MainActor (HomeScreenAction, AppModel) -> Void)?
    /// Asks the user for read access to a folder (the folder of a file from Finder, whose neighbours a sandboxed
    /// app cannot read); returns the folder the user chose, nil when the user refused.
    public var folderAccessRequest: (@MainActor (URL) async -> URL?)?
    /// Called when links or files wait and no window has registered (the app runs without windows, with the icon in
    /// the menu bar): the host opens the main window, which then drains the queue. Called once per wait.
    ///
    /// The system may hand over a file before the host has set this (at a cold start `application(_:open:)` can come
    /// before `applicationDidFinishLaunching`): setting it while files wait without a window asks at once, so the
    /// file is not left waiting for a window that nobody opens (issue #1022).
    public var needsWindow: @MainActor () -> Void = {} {
        didSet {
            compact()
            guard requestedWindow, windows.isEmpty, hasWaitingItems else { return }
            ExternalOpenLog.notice("no window yet, the host can open one now: asking")
            needsWindow()
        }
    }
    private var requestedWindow = false
    private var hasWaitingItems: Bool {
        !queue.isEmpty || !actionQueue.isEmpty || !fileQueue.isEmpty || !themeQueue.isEmpty
    }

    public init() {}

    /// The window has restored its vault (or has none) and can take a link.
    public func register(_ model: AppModel) {
        compact()
        if !windows.contains(where: { $0.model === model }) { windows.append(Window(model: model)) }
        if !fileQueue.isEmpty {
            ExternalOpenLog.notice(
                "window \(ExternalOpenLog.id(model)) ready (vault open: \(model.session != nil)), files waiting \(fileQueue.count)"
            )
        }
        requestedWindow = false
        drain()
    }

    /// The models of the windows that are open now.
    public var openModels: [AppModel] { windows.compactMap(\.model) }

    /// The window the user works in (the one that was key last), else the first window with a vault open.
    public var activeModel: AppModel? {
        if let lastActive, lastActive.session != nil { return lastActive }
        return openModels.first { $0.session != nil }
    }

    public func unregister(_ model: AppModel) {
        windows.removeAll { $0.model === model || $0.model == nil }
        if lastActive === model { lastActive = nil }
    }

    /// The window is the one the user works in; a link that does not name an open vault goes there.
    public func markActive(_ model: AppModel) {
        lastActive = model
    }

    /// Takes a URL the system handed to the app. Anything but a `note62://open` URL is ignored; a URL that is one
    /// but not a valid link gives an alert.
    public func handle(_ urls: [URL]) {
        let own = urls.filter {
            $0.scheme?.lowercased() == NoteLink.scheme && $0.host?.lowercased() == NoteLink.openHost
                || performAction != nil && HomeScreenAction(link: $0) != nil
        }
        // Files from Finder (docs/09): only the supported types, the rest is ignored.
        let files = urls.filter { $0.isFileURL && ExternalFileTypes.isSupported($0) }
        // Themes (`.note62theme`) are installed, not opened as a note: the window asks first.
        let themes = urls.filter { ExternalFileTypes.isTheme($0) }
        guard !own.isEmpty || !files.isEmpty || !themes.isEmpty else { return }
        queue.append(contentsOf: own)
        fileQueue.append(contentsOf: files)
        themeQueue.append(contentsOf: themes)
        if !files.isEmpty {
            compact()
            ExternalOpenLog.notice(
                "received \(files.count) file(s), queued \(fileQueue.count), windows ready \(windows.count)")
        }
        drain()
    }

    /// Carries out an item of the app icon menu in the window that takes it, once one is ready. No URL leads here
    /// for an item without a ``HomeScreenAction/link``.
    public func request(_ action: HomeScreenAction) {
        actionQueue.append(action)
        drain()
    }

    func compact() {
        windows.removeAll { $0.model == nil }
    }

    private func drain() {
        guard !isDraining, hasWaitingItems else { return }
        compact()
        guard !windows.isEmpty else {
            if !requestedWindow {
                requestedWindow = true
                ExternalOpenLog.notice("no window ready: waiting for one, asking the host")
                needsWindow()
            }
            return
        }
        isDraining = true
        Task { @MainActor in
            while hasWaitingItems {
                compact()
                guard !windows.isEmpty else { break }
                if !themeQueue.isEmpty {
                    let url = themeQueue.removeFirst()
                    (lastActive ?? windows.compactMap(\.model).first)?.pendingThemeFiles.append(url)
                } else if !queue.isEmpty {
                    await open(url: queue.removeFirst())
                } else if !actionQueue.isEmpty {
                    carryOut(actionQueue.removeFirst())
                } else {
                    await openFile(fileQueue.removeFirst())
                }
            }
            isDraining = false
            didHandle()
        }
    }

    private func carryOut(_ action: HomeScreenAction) {
        // A window that has not registered yet (the one used last may still restore its vault) cannot take it.
        let ready = openModels
        let used = ready.first { $0 === lastActive && $0.session != nil }
        if let model = used ?? ready.first(where: { $0.session != nil }) ?? ready.first {
            performAction?(action, model)
        }
    }

    /// Opens the note of one link, or sets the alert of a window. Returns the failure for tests.
    @discardableResult
    func open(url: URL) async -> NoteLinkFailure? {
        if let action = HomeScreenAction(link: url) {
            carryOut(action)
            return nil
        }
        guard let link = NoteLink(url: url) else { return report(.invalidLink, on: nil) }
        let target: AppModel
        switch await window(for: link) {
        case .failure(let failure): return report(failure, on: nil)
        case .success(nil): return nil  // the vault did not open: that window shows why
        case .success(let model?): target = model
        }
        guard let session = target.session, let path = await notePath(of: link.noteID, in: session) else {
            let name = target.session?.vault.name ?? ""
            return report(.noteNotFound(vault: name, noteID: link.noteID), on: target)
        }
        session.open(path)
        didShow(target)
        return nil
    }

    /// The path of the note with the stable ID, by the index of the vault only: of notes that share it, the one
    /// whose path sorts first (``VaultIndex/note(stableID:)``). A link that starts the app waits for the first run of
    /// the index. Nil when no note has the ID, or the note it names is not one the tree opens.
    private func notePath(of noteID: String, in session: VaultSession) async -> String? {
        // A vault that is still being read has no index to wait for yet.
        await session.waitForStart()
        await session.waitForIndex()
        guard let index = session.index, let note = try? await index.note(stableID: noteID),
            let item = session.root.item(at: note.path), item.opensInEditor,
            (try? session.vault.url(for: note.path)) != nil
        else { return nil }
        return note.path
    }

    /// The window whose vault is the one of the link: an open one, else the one that opens it. `nil` for a vault
    /// that failed to open.
    private func window(for link: NoteLink) async -> Result<AppModel?, NoteLinkFailure> {
        let live = windows.compactMap(\.model)
        // An open vault first (the window the user works in when two have it), then a remembered one.
        let open = live.filter { $0.session?.vault.id == link.vaultID }
        if let model = open.first(where: { $0 === lastActive }) ?? open.first { return .success(model) }
        guard let source = lastActive ?? live.first else { return .failure(.invalidLink) }
        source.refreshRecents()
        guard let recent = source.recents.first(where: { $0.id == link.vaultID }) else {
            return .failure(.vaultNotKnownYet)
        }
        return await window(opening: recent, live: live)
    }

    /// A window without a vault takes it; else the window the user works in (it swaps its vault, as the menu
    /// does). `nil` when the vault failed to open: that window shows why.
    private func window(opening recent: RecentVault, live: [AppModel]) async -> Result<AppModel?, NoteLinkFailure> {
        let free = live.first { $0.session == nil && !$0.isOpening }
        let model = free ?? lastActive ?? live[0]
        await model.open(recent: recent)
        return .success(model.session?.vault.id == recent.id ? model : nil)
    }

    private func report(_ failure: NoteLinkFailure, on model: AppModel?) -> NoteLinkFailure {
        let shown = model ?? lastActive ?? windows.compactMap(\.model).first
        shown?.linkFailure = failure
        if let shown { didShow(shown) }
        return failure
    }
}
