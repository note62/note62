import Foundation
import Observation
import VaultKit

/// Why a link `note62://open?…` did not open a note (docs/10). The window of the app shows it as an alert; nothing
/// else is opened.
public enum NoteLinkFailure: Error, Equatable, Identifiable, Sendable {
    /// The text is not a valid open link (wrong host, missing or unsafe parameters).
    case invalidLink
    /// No remembered vault has this name.
    case unknownVault(String)
    /// More remembered vaults have this name, so the link does not say which one it means.
    case ambiguousVault(String)
    /// The vault is open but has no note at this path.
    case noteNotFound(vault: String, path: String)
    /// No vault here has the ID of the link yet (a vault that has not synced on this device, or has not taken the
    /// ID of its server), and not exactly one vault holds the note (#1026). The alert names no vault.
    case vaultNotKnownYet

    public var id: String {
        switch self {
        case .invalidLink: "invalid"
        case .unknownVault(let name): "unknown:\(name)"
        case .ambiguousVault(let name): "ambiguous:\(name)"
        case .noteNotFound(let vault, let path): "note:\(vault):\(path)"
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
        case .unknownVault(let name):
            String(
                localized:
                    "Note62 does not know a vault called “\(name)”. Open it once with Open Vault and try the link again."
            )
        case .ambiguousVault(let name):
            String(localized: "More vaults are called “\(name)”, so the link does not say which one it means.")
        case .noteNotFound(let vault, let path):
            String(localized: "There is no note “\(path)” in the vault “\(vault)”.")
        case .vaultNotKnownYet:
            String(
                localized:
                    "Note62 does not know the vault of this link yet. Sync the vault on this device first and try the link again."
            )
        }
    }
}

/// Opens the notes that links `note62://open?id=…&path=…[&vault=…]` point to (docs/10): finds the vault by its ID,
/// else by name, among the vaults the windows have open and the remembered ones, and opens the note the way a click in the tree does.
///
/// Windows report themselves with ``register(_:)`` once they have restored their vault, so a link that starts the
/// app waits for that. Only the host `open` is acted on; the other `note62://` URLs (the preview of the app uses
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
    /// Files that Finder opened (`openFile(_:)`), waiting for a window with its vault restored.
    var fileQueue: [URL] = []
    /// Theme packages from Finder, waiting for a window.
    var themeQueue: [URL] = []
    private var isDraining = false
    /// Called after a link was handled, so the host can bring the app to the front.
    public var didHandle: @MainActor () -> Void = {}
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
    /// Tests only: runs when the lookup of a note's path in the remembered vaults has finished, before the windows
    /// are looked at (what the user does meanwhile).
    var pathLookupDidFinish: (@MainActor () async -> Void)?
    private var hasWaitingItems: Bool { !queue.isEmpty || !fileQueue.isEmpty || !themeQueue.isEmpty }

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

    func compact() {
        windows.removeAll { $0.model == nil }
    }

    private func drain() {
        guard !isDraining, !queue.isEmpty || !fileQueue.isEmpty || !themeQueue.isEmpty else { return }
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
            while !queue.isEmpty || !fileQueue.isEmpty || !themeQueue.isEmpty {
                compact()
                guard !windows.isEmpty else { break }
                if !themeQueue.isEmpty {
                    let url = themeQueue.removeFirst()
                    (lastActive ?? windows.compactMap(\.model).first)?.pendingThemeFiles.append(url)
                } else if !queue.isEmpty {
                    await open(url: queue.removeFirst())
                } else {
                    await openFile(fileQueue.removeFirst())
                }
            }
            isDraining = false
            didHandle()
        }
    }

    /// Opens the note of one link, or sets the alert of a window. Returns the failure for tests.
    @discardableResult
    func open(url: URL) async -> NoteLinkFailure? {
        guard let link = NoteLink(url: url) else { return report(.invalidLink, on: nil) }
        let target: AppModel
        switch await window(for: link) {
        case .failure(let failure): return report(failure, on: nil)
        case .success(nil): return nil  // the vault did not open: that window shows why
        case .success(let model?): target = model
        }
        guard let session = target.session, let item = session.root.item(at: link.path), item.opensInEditor,
            (try? session.vault.url(for: link.path)) != nil
        else {
            let name = target.session?.vault.name ?? link.vault ?? ""
            return report(.noteNotFound(vault: name, path: link.path), on: target)
        }
        session.open(link.path)
        return nil
    }

    /// The window whose vault is the one of the link: an open one, else the one that opens it. `nil` for a vault
    /// that failed to open.
    private func window(for link: NoteLink) async -> Result<AppModel?, NoteLinkFailure> {
        let live = windows.compactMap(\.model)
        // The ID is looked up first (open vaults, then remembered ones); the name only when the ID matches none.
        if let id = link.vaultID {
            let byID = live.filter { $0.session?.vault.id == id }
            if let model = byID.first(where: { $0 === lastActive }) ?? byID.first { return .success(model) }
        }
        let matching = live.filter { $0.session.map { link.names(vault: $0.vault.name) } ?? false }
        let openByName = matching.first(where: { $0 === lastActive }) ?? matching.first
        // An open vault with the right name wins over opening a remembered one by ID only when the link has no ID.
        guard let source = lastActive ?? live.first else { return .failure(.invalidLink) }
        source.refreshRecents()
        var candidates: [RecentVault] = []
        if let id = link.vaultID { candidates = source.recents.filter { $0.id == id } }
        if candidates.isEmpty {
            if let openByName { return .success(openByName) }
            candidates = source.recents.filter { link.names(vault: $0.name) }
        }
        let label = link.vault ?? link.vaultID?.uuidString.lowercased() ?? ""
        guard let recent = candidates.first else {
            // An ID nobody here has yet (#1026): the vault that alone holds the note, else the alert.
            guard link.vaultID != nil else { return .failure(.unknownVault(label)) }
            return await windowHoldingNote(of: link, source: source)
        }
        guard Set(candidates.map(\.id)).count == 1 else { return .failure(.ambiguousVault(label)) }
        return await window(opening: recent, live: live)
    }

    /// A window without a vault takes it; else the window the user works in (it swaps its vault, as the menu
    /// does). `nil` when the vault failed to open: that window shows why.
    func window(opening recent: RecentVault, live: [AppModel]) async -> Result<AppModel?, NoteLinkFailure> {
        let free = live.first { $0.session == nil && !$0.isOpening }
        let model = free ?? lastActive ?? live[0]
        await model.open(recent: recent)
        return .success(model.session?.vault.id == recent.id ? model : nil)
    }

    private func report(_ failure: NoteLinkFailure, on model: AppModel?) -> NoteLinkFailure {
        let shown = model ?? lastActive ?? windows.compactMap(\.model).first
        shown?.linkFailure = failure
        return failure
    }
}
