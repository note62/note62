import Foundation
import Observation
import SyncKit
import VaultKit

/// State of one app window: no vault yet (welcome screen), opening a vault, or a vault is open.
/// Remembers the vaults (bookmarks) and restores the last one.
@MainActor
@Observable
public final class AppModel {
    public enum Phase {
        case welcome
        case opening
        case vault(VaultSession)
    }

    public private(set) var phase: Phase = .welcome
    public private(set) var recents: [RecentVault] {
        didSet { refreshContainer() }
    }
    /// Folders in Documents that are vaults beside the remembered ones (iPhone and iPad, #1213).
    public internal(set) var unlistedVaults: [URL] = []
    /// Remembered vaults of Documents whose folder is gone (see ``listedRecents``).
    public internal(set) var missingContainerVaults: Set<UUID> = []
    /// The vaults in Documents; `nil` on the Mac.
    @ObservationIgnored public let container: VaultContainer?
    /// The last failure to open a vault; the view shows it and clears it.
    public var failure: OpenFailure?
    /// The last link `note62://open?…` that opened nothing; the view shows it and clears it.
    public var linkFailure: NoteLinkFailure?
    /// The last file from Finder that could not be shown; the view shows it and clears it.
    public var fileFailure: ExternalFileFailure?
    /// `.note62theme` files from Finder that wait for the confirmation of the installation (docs/14); the window
    /// takes the first one and removes it.
    public var pendingThemeFiles: [URL] = []
    /// The window shows the "New Vault" dialog.
    public var isCreatingVault = false

    @ObservationIgnored let store: any VaultStore
    @ObservationIgnored private let allBookmarks: BookmarkService
    private var bookmarks: BookmarkService {
        guard opensQuietly else { return allBookmarks }
        return BookmarkService(make: allBookmarks.make, resolve: allBookmarks.resolveQuietly)
    }
    /// Nothing may ask the user for anything while a vault opens (the start at login, docs/09).
    @ObservationIgnored public var opensQuietly = false
    /// Called with the ID of a vault right before its session is made.
    @ObservationIgnored public var vaultWillOpen: @MainActor (UUID) -> Void = { _ in }
    @ObservationIgnored private let trash: TrashLocation
    @ObservationIgnored private let welcomeNote: @MainActor () -> WelcomeNote
    @ObservationIgnored private let watcherBackend: VaultWatchBackend
    @ObservationIgnored private let indexLocation: IndexLocation
    @ObservationIgnored private var enrichment: IndexEnrichment
    @ObservationIgnored private var readsAttachments: Bool
    @ObservationIgnored private let recentsStore: (any NoteRecentsStore)?
    @ObservationIgnored private let workspaceStore: (any WorkspaceStore)?
    @ObservationIgnored private let trashSweepStore: (any TrashSweepStore)?
    @ObservationIgnored private let gitSyncNoticeStore: (any GitSyncNoticeStore)?
    @ObservationIgnored private let lockServices: LockServices
    @ObservationIgnored let syncServices: SyncServices?
    /// `Application Support`, where the version history of each vault is; without it moved notes keep their versions
    /// where they are (tests).
    @ObservationIgnored let applicationSupport: URL?
    /// Where the settings of the vaults are (the adoption of the shared vault ID renames them, #1008).
    @ObservationIgnored let defaults: UserDefaults
    /// The tokens of remote agents kept under the vault ID (moved by the adoption of the shared vault ID).
    @ObservationIgnored let agentTokens: RemoteAgentTokens?
    /// The adoption of the shared vault ID in progress, and the vaults whose adoption failed in this run of the app.
    @ObservationIgnored var vaultIDAdoption = VaultIDAdoptionState()
    /// Identifies the latest request to open a vault; results of older requests are dropped.
    @ObservationIgnored var openRequest = 0
    /// The file from outside whose card the session had when a vault began opening, with the folder of that vault:
    /// the session of the same folder shows it again (``beginOpening()``). The card is kept until then: it holds the
    /// access to the file. Only the opening that began then (its token) takes it.
    @ObservationIgnored var carriedExternalFile: CarriedExternalFile?
    /// The session whose lost folder was reported while it still holds unsaved text.
    @ObservationIgnored private var reportedRootLoss: ObjectIdentifier?
    @ObservationIgnored private let now: @MainActor () -> Date
    /// Called with the IDs of vaults that stopped being usable from this app: removed from the list, or their folder
    /// is gone or no longer reachable. The host takes their entries out of the system search (Spotlight).
    @ObservationIgnored public var vaultsDidBecomeUnavailable: @MainActor ([UUID]) -> Void = { _ in }
    /// What the host moves when a vault takes the ID of its server, as the last step of the adoption. When it throws,
    /// the adoption stays unfinished, so the old ID is not reported to ``vaultsDidBecomeUnavailable``, and the next
    /// opening of a vault runs it again.
    @ObservationIgnored public var vaultIDStep: VaultIDAdoption.Step = { _, _ in }
    /// Asks whether the typed text of these notes, which can be written nowhere, is discarded (``mayLeave()``). The
    /// app shows the question; without one the vault stays.
    @ObservationIgnored public var confirmDiscard: @MainActor ([String]) async -> Bool = { _ in false }
    /// The question that is on screen: whoever wants to leave meanwhile gets its answer.
    @ObservationIgnored var leaveDecision: Task<Bool, Never>?

    public init(
        store: any VaultStore,
        bookmarks: BookmarkService = .live,
        container: VaultContainer? = nil,
        trash: TrashLocation = .live,
        welcomeNote: @escaping @MainActor () -> WelcomeNote,
        watcherBackend: VaultWatchBackend = .automatic,
        indexLocation: IndexLocation = .none,
        enrichment: IndexEnrichment = .none,
        readsAttachments: Bool = false,
        recentsStore: (any NoteRecentsStore)? = nil,
        workspaceStore: (any WorkspaceStore)? = nil,
        trashSweepStore: (any TrashSweepStore)? = nil,
        gitSyncNoticeStore: (any GitSyncNoticeStore)? = nil,
        lockServices: LockServices = LockServices(),
        syncServices: SyncServices? = nil,
        applicationSupport: URL? = nil,
        defaults: UserDefaults = .standard,
        agentTokens: RemoteAgentTokens? = nil,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.store = store
        self.container = container
        allBookmarks = container?.bookmarks(bookmarks) ?? bookmarks
        self.trash = trash
        self.welcomeNote = welcomeNote
        self.watcherBackend = watcherBackend
        self.indexLocation = indexLocation
        self.enrichment = enrichment
        self.readsAttachments = readsAttachments
        self.recentsStore = recentsStore
        self.workspaceStore = workspaceStore
        self.trashSweepStore = trashSweepStore
        self.gitSyncNoticeStore = gitSyncNoticeStore
        self.lockServices = lockServices
        self.syncServices = syncServices
        self.applicationSupport = applicationSupport
        self.defaults = defaults
        self.agentTokens = agentTokens
        self.now = now
        self.recents = store.recents.sorted { $0.lastOpened > $1.lastOpened }
        refreshContainer()
    }

    /// The open vault, if any.
    public var session: VaultSession? {
        if case .vault(let session) = phase { return session }
        return nil
    }

    /// A vault is being opened (also the end of an opening, successful or not, is a change of this).
    public var isOpening: Bool {
        if case .opening = phase { return true }
        return false
    }

    /// Switches the semantic search and the reading of attachments on or off, also in the vault that is open.
    public func setEnrichment(_ new: IndexEnrichment) {
        enrichment = new
        session?.setEnrichment(new)
    }

    /// Switches the reading of the text of attachments on or off, also in the vault that is open.
    public func setReadsAttachments(_ new: Bool) {
        readsAttachments = new
        session?.setReadsAttachments(new)
    }

    // MARK: - Opening

    /// The vault that was open last (what ``restoreLastVault()`` opens).
    public var lastVaultID: UUID? { store.lastVaultID }

    /// Opens the vault used last. Without one (or when it cannot be opened) the welcome screen stays.
    public func restoreLastVault(start: VaultStart = .byHand) async {
        // A vault that is being opened (a window restored to its own vault) is not replaced by the last one.
        if case .opening = phase { return }
        guard session == nil, let id = store.lastVaultID, let recent = recents.first(where: { $0.id == id }) else {
            return
        }
        await open(recent: recent, start: start)
    }

    /// Off for a model that opens a vault behind the user's back (a button of a notification in the background): the
    /// vault used last and the order of the list stay as they are.
    @ObservationIgnored public var remembersOpenedVaults = true

    /// What ``retryOpening()`` does: the last opening, once more.
    @ObservationIgnored private var lastOpening: (@MainActor () async -> Void)?

    /// "Try Again" of an opening that failed (``OpenFailure/canRetry``).
    public func retryOpening() async {
        await lastOpening?()
    }

    /// Opens a vault from the list of remembered vaults.
    public func open(recent: RecentVault, start: VaultStart = .byHand) async {
        guard await mayLeave() else { return }
        lastOpening = { [weak self] in await self?.open(recent: recent, start: start) }
        let name = recent.name
        let token = beginOpening()
        let resolved: (url: URL, isStale: Bool)
        do {
            resolved = try bookmarks.resolve(recent.bookmark)
        } catch {
            fail(.bookmarkUnresolvable(name: name), token: token)
            if token == openRequest { vaultsDidBecomeUnavailable([recent.id]) }
            return
        }
        // The bookmark followed the folder into the Trash: a vault is not opened from there (and never written to).
        if trash.contains(resolved.url) {
            trashedRecents.insert(recent.id)
            fail(.inTrash(name: name, vaultID: recent.id), token: token)
            if token == openRequest { vaultsDidBecomeUnavailable([recent.id]) }
            return
        }
        let scope = SecurityScope(url: resolved.url)
        // A stale bookmark still resolves, but must be replaced by a fresh one or it stops working soon.
        var fresh: Data?
        if resolved.isStale { fresh = try? bookmarks.make(resolved.url) }
        await open(
            scope: scope, name: name, bookmark: remembersOpenedVaults ? fresh ?? recent.bookmark : nil, welcome: false,
            token: token, start: start)
        // The folder is gone: nothing in the system search could be opened any more.
        if token == openRequest, failure == .folderMissing(name: name) { vaultsDidBecomeUnavailable([recent.id]) }
    }

    /// Opens a folder the user has just chosen (a folder from `NSOpenPanel` carries security-scoped access).
    /// - Parameter createWelcomeNote: for a new vault: writes the sample note when the folder has no notes.
    public func open(folder url: URL, createWelcomeNote: Bool = false, remember: Bool = true) async {
        guard await mayLeave() else { return }
        // The scope is held so that the folder stays reachable for another try.
        let held = SecurityScope(url: url)
        lastOpening = { [weak self] in
            _ = held
            await self?.open(folder: url, createWelcomeNote: createWelcomeNote, remember: remember)
        }
        let token = beginOpening()
        let scope = SecurityScope(url: url)
        let bookmark: Data?
        if remember {
            do {
                bookmark = try bookmarks.make(url)
            } catch {
                fail(
                    .other(name: url.lastPathComponent, message: (error as NSError).localizedDescription), token: token)
                return
            }
        } else {
            bookmark = nil
        }
        await open(
            scope: scope, name: url.lastPathComponent, bookmark: bookmark, welcome: createWelcomeNote,
            token: token)
    }

    func open(
        scope: SecurityScope, name: String, bookmark: Data?, welcome: Bool, token: Int, start: VaultStart = .byHand
    ) async {
        let note = welcome ? welcomeNote() : nil
        // An adoption of the shared vault ID that a crash left unfinished: the folder is reachable now.
        await finishPendingVaultIDAdoptions()
        let result = await OffMain.job { () -> Result<Vault, OpenFailure> in
            do {
                let vault = try Vault.open(at: scope.url)
                // Never overwrite an existing file: an ignore rule can hide notes from the scan.
                if let note, try vault.scan().notes.isEmpty {
                    let target = vault.rootURL.appendingPathComponent(note.fileName)
                    if (try? FileManager.default.attributesOfItem(atPath: target.path)) == nil {
                        _ = try vault.writeNote(note.text, to: note.fileName)
                        // The sync must not carry it to a server that already holds a vault (#976).
                        vault.recordStarterFile(note.fileName)
                    }
                }
                return .success(vault)
            } catch {
                return .failure(OpenFailure(error, name: name))
            }
        }.value
        // A newer request to open a vault replaced this one while it was running.
        guard token == openRequest else { return }
        switch result {
        case .failure(let failure):
            fail(failure, token: token)
        case .success(let vault):
            if Self.adoptingVaultIDs.contains(vault.id) {
                // Another window is giving the vault the server's ID: open it under the ID it ends with.
                await Self.waitForAdoption(of: vault.id)
                await open(scope: scope, name: name, bookmark: bookmark, welcome: welcome, token: token, start: start)
                return
            }
            if let bookmark { remember(vault, bookmark: bookmark) }
            vaultWillOpen(vault.id)
            let session = VaultSession(
                vault: vault, scope: scope, watcherBackend: watcherBackend, indexLocation: indexLocation,
                recentsStore: recentsStore, workspaceStore: workspaceStore, trashSweepStore: trashSweepStore,
                gitSyncNoticeStore: gitSyncNoticeStore, lockServices: lockServices, sync: syncServices,
                versionHistoryDirectory: applicationSupport.map {
                    VaultSupportFolders.history(applicationSupport: $0, vaultID: vault.id)
                }, preferences: .standard)
            session.keepsEntryDrafts(in: applicationSupport)
            session.startMode = start
            session.setEnrichment(enrichment)
            session.setReadsAttachments(readsAttachments)
            session.rootDidDisappear = { [weak self, weak session] in
                guard let self, let session else { return }
                self.vaultRootDidDisappear(session)
            }
            trashedRecents.remove(vault.id)
            watchServerVaultID(of: session)
            phase = .vault(session)
            // Before the start: whatever arrives while the session starts (another file, a link, a click) is newer and
            // replaces the card; the start itself restores the tabs under it (`VaultSession.start()`).
            await showCarriedExternalFile(in: session, token: token)
            await session.start()
            if let note, session.root.item(at: note.fileName) != nil { session.select(note.fileName) }
        }
    }

    func beginOpening() -> Int {
        openRequest += 1
        if let session {
            // The card of a file from outside lives in the session: when the same vault opens again (the app gives it
            // the server's ID, a reopen), the new session shows it again instead of dropping it (issue #1022).
            carriedExternalFile = session.externalFile.map {
                CarriedExternalFile(card: $0, root: session.vault.rootURL, token: openRequest)
            }
        }
        session?.stop()
        phase = .opening
        return openRequest
    }

    /// Shows the card that the session closed by the opening had, when the same folder opened again; a card of
    /// another vault's window does not follow into a different vault.
    private func showCarriedExternalFile(in session: VaultSession, token: Int) async {
        guard let carried = carriedExternalFile, carried.token == token, token == openRequest, !session.isStopped else {
            return
        }
        carriedExternalFile = nil
        guard carried.root.standardizedFileURL.path == session.vault.rootURL.standardizedFileURL.path else { return }
        ExternalOpenLog.notice(
            "vault opened again in window \(ExternalOpenLog.id(self)): "
                + "the card goes to session \(ExternalOpenLog.id(session))"
        )
        if let failure = await session.showExternalFile(carried.card.url) {
            ExternalOpenLog.error("not shown again: \(failure.logReason), the window shows an alert")
            fileFailure = failure
        }
    }

    private func fail(_ failure: OpenFailure, token: Int) {
        guard token == openRequest else { return }
        carriedExternalFile = nil
        phase = .welcome
        self.failure = failure
    }

    private func remember(_ vault: Vault, bookmark: Data) {
        // Merge into what is stored now: other windows may have changed the list since this model loaded it.
        var list = store.recents.filter { $0.id != vault.id }
        list.insert(RecentVault(id: vault.id, name: vault.name, bookmark: bookmark, lastOpened: now()), at: 0)
        store.recents = list
        recents = Self.sorted(list)
        store.lastVaultID = vault.id
    }

    private static func sorted(_ list: [RecentVault]) -> [RecentVault] {
        list.sorted { $0.lastOpened > $1.lastOpened }
    }

    /// The folder of a remembered vault (its bookmark resolved, no access is started); `nil` when it cannot be resolved.
    func rememberedFolder(of recent: RecentVault) -> URL? {
        try? bookmarks.resolve(recent.bookmark).url
    }

    /// Remembered vaults whose folder is in the Trash: shown as unavailable (see ``refreshTrashedRecents()``).
    public private(set) var trashedRecents: Set<UUID> = []

    /// Looks up which remembered vaults lie in the Trash now. Resolving bookmarks touches the disk, so it runs off
    /// the main thread.
    public func refreshTrashedRecents() async {
        let list = recents
        let bookmarks = bookmarks
        let trash = trash
        let found = await OffMain.job {
            Set(
                list.compactMap { recent -> UUID? in
                    guard let url = try? bookmarks.resolve(recent.bookmark).url else { return nil }
                    return trash.contains(url) ? recent.id : nil
                })
        }.value
        if found != trashedRecents { trashedRecents = found }
    }

    /// The folder of the open vault is gone or was moved away (to the Trash, for instance): the vault is closed
    /// instead of editing files in a place the user does not see (never in the Trash).
    private func vaultRootDidDisappear(_ session: VaultSession) {
        guard self.session === session else { return }
        let vault = session.vault
        let moved = vault.currentRootLocation().map(trash.contains) ?? false
        // Typed text that cannot be written (the folder is not there) stays on screen: closing would lose it. The
        // user is told once; restoring the folder lets the saving go on.
        // A value still typed beside the note is text that would be lost too.
        session.commitPendingForms()
        if session.hasUnsavedText() {
            if reportedRootLoss != ObjectIdentifier(session) {
                reportedRootLoss = ObjectIdentifier(session)
                failure = moved ? .inTrash(name: vault.name, vaultID: vault.id) : .folderMissing(name: vault.name)
            }
            return
        }
        closeVault()
        if moved { trashedRecents.insert(vault.id) }
        failure = moved ? .inTrash(name: vault.name, vaultID: vault.id) : .folderMissing(name: vault.name)
        vaultsDidBecomeUnavailable([vault.id])
    }

    /// The folder of a remembered vault when it still exists on disk; `nil` when the bookmark cannot be resolved or the
    /// folder is gone (moved or deleted). Never creates the folder.
    public func existingFolder(of recent: RecentVault) -> URL? {
        rememberedFolder(of: recent).flatMap(VaultLocation.existingFolder)
    }

    /// Whether the folder of a remembered vault is there, and not in the Trash. Never creates it.
    public func isFolderAvailable(of recent: RecentVault) -> Bool {
        existingFolder(of: recent).map { !trash.contains($0) } ?? false
    }

    /// The folder path of a remembered vault for a tooltip (home folder shown as `~`); `nil` when it cannot be resolved.
    public func displayPath(of recent: RecentVault) -> String? {
        rememberedFolder(of: recent).map { VaultLocation.displayPath(of: $0) }
    }

    /// Reloads the list of vaults from the shared store (other windows may have changed it).
    public func refreshRecents() {
        let list = Self.sorted(store.recents)
        if list != recents { recents = list } else { refreshContainer() }
    }

    /// Removes the remembered vault with this ID from the list (the alert about a vault in the Trash offers it).
    public func forget(vaultID id: UUID) {
        if let recent = store.recents.first(where: { $0.id == id }) ?? recents.first(where: { $0.id == id }) {
            forget(recent)
        }
    }

    /// Opens the remembered vault `id`, reading the shared list first (another window or the menu may have added it
    /// after this model was made).
    /// - Returns: whether that vault is open now.
    @discardableResult
    public func open(recentID id: UUID, start: VaultStart = .byHand) async -> Bool {
        refreshRecents()
        if session?.vault.id == id { return true }
        guard let recent = recents.first(where: { $0.id == id }) else { return false }
        await open(recent: recent, start: start)
        return session?.vault.id == id
    }

    // MARK: - Closing and forgetting

    /// Closes the open vault and returns to the welcome screen. The vault stays in the list of vaults. With typed text
    /// that would be lost, the person is asked first and the vault closes only when they discard it.
    public func closeVault() {
        guard leaveDecision == nil else { return }
        guard notesAtRiskOnQuit().isEmpty else {
            let asked = session
            Task { if await mayLeave(), session === asked { closeLeftVault() } }
            return
        }
        closeLeftVault()
    }

    private func closeLeftVault() {
        let closed = session?.vault.id
        cancelPendingOpen()
        session?.stop()
        phase = .welcome
        // The last vault is shared by all windows: another window may have opened another vault since, and that one
        // stays the one the next window restores.
        if store.lastVaultID == closed { store.lastVaultID = nil }
    }

    /// Stops watching (the window is going away) without touching the remembered last vault.
    /// A vault that is still being opened is not opened afterwards: the request is dropped and the model returns to
    /// the welcome screen (the `Task` waiting for the open has nothing left to start).
    public func shutdown() {
        cancelPendingOpen()
        session?.stop()
    }

    /// The window is gone and `session` stays open without one (``WindowlessVault``): nothing of the window is called or
    /// shown any more, and the vault is the one the next window opens, also when another window opened one after it.
    func windowDidClose(leaving session: VaultSession) {
        confirmDiscard = { _ in false }
        vaultWillOpen = { _ in }
        failure = nil
        linkFailure = nil
        fileFailure = nil
        isCreatingVault = false
        carriedExternalFile = nil
        if store.lastVaultID != session.vault.id { store.lastVaultID = session.vault.id }
    }

    /// Names of the notes of the open vault whose typed text quitting would lose (nowhere to keep a copy of it).
    public func notesAtRiskOnQuit() -> [String] {
        session?.notesAtRiskOnQuit() ?? []
    }

    /// The quit that asked for ``notesAtRiskOnQuit()`` was cancelled.
    public func quitWasCancelled() {
        session?.quitWasCancelled()
    }

    /// Invalidates an open that is still waiting for the vault: its continuation sees an outdated request and
    /// creates no session.
    private func cancelPendingOpen() {
        guard case .opening = phase else { return }
        openRequest += 1
        phase = .welcome
    }

    /// Removes a vault from the list of remembered vaults (the folder on disk is left alone).
    public func forget(_ recent: RecentVault) {
        trashedRecents.remove(recent.id)
        let list = store.recents.filter { $0.id != recent.id }
        store.recents = list
        recents = Self.sorted(list)
        if store.lastVaultID == recent.id { store.lastVaultID = nil }
        // The text kept of an open capture sheet goes with the vault (docs/09).
        if let applicationSupport {
            CaptureDraftStore(applicationSupport: applicationSupport, vaultID: recent.id).remove()
            JournalDraftStore(applicationSupport: applicationSupport, vaultID: recent.id).removeAll()
        }
        vaultsDidBecomeUnavailable([recent.id])
    }
}
