import Foundation
import IndexKit
import MCPKit
import SyncKit
import VaultKit

/// Everything of one vault: the vault, its index, state, MCP sessions, calendar cache, WebDAV store and change log.
/// Nothing in here is shared with another vault (docs/13, "Více vaultů"): a request of one vault can neither see
/// nor change what belongs to another, and a vault that fails to index leaves the others running.
final class VaultService: Sendable {
    /// What the MCP server tells an agent when it connects (the write tools for a token that may write).
    static let serverInstructions = """
        Access to a Note62 vault of Markdown notes. Use search_notes to find notes, read_note to read one \
        (long notes come in parts), list_notes to browse folders, get_backlinks for links between notes and \
        list_tasks for the tasks. Locked notes cannot be read. To save a file (an image, a PDF), ask \
        request_upload for a one-time address and send the file to it with HTTP PUT, not as base64. \
        A token with the write permission can also \
        create_note, append_to_note, edit_note, add_task, update_task, move_note, archive_note, delete_note and \
        delete_file (to the trash, not for good), list_trash, restore_from_trash and empty_trash (for good, only \
        when the owner asks); to get rid of a note prefer archive_note to deleting it. For exact edits use \
        get_outline (headings with line numbers), insert_into_note, set_properties (frontmatter) and write_note \
        (replaces a whole note; needs the version from read_note and refuses if the note changed). Tags: add_tag, \
        remove_tag, rename_tag (whole vault); folders: create_folder, move_folder, \
        delete_folder (whole folder to the trash); files: write_attachment (base64, small files), move_file. \
        History: list_versions, read_version, restore_version; get_daily_note (create: true makes it from the \
        template); complete_task ticks a task. For habits there are list_habits and get_habit, and with the write \
        permission log_habit (checks a day of a habit) and unlog_habit (takes it back). \
        Every change is kept in the \
        version history and logged.
        """
    let name: String
    let vault: Vault
    /// The ID the clients of the vault share (#1008, ``ServerVaultID``): the one to tell others, while the state of
    /// the server stays under the ID of its own `vault.json`.
    let sharedID: UUID
    let index: VaultIndex
    /// The one indexer of the vault: it keeps the identities of tasks that a move rewrote until the watcher indexes them.
    let indexer: VaultIndexer
    let state: ServerState
    /// The tokens that may use MCP / WebDAV of this vault (a token opens the vaults and scopes it names, no others).
    /// Asked for at every request, so a token revoked in the token store stops working at once.
    var mcpAuthenticator: TokenAuthenticator {
        TokenAuthenticator(tokens: registry.tokens(vault: name, scope: .mcp))
    }
    var uploadAuthenticator: TokenAuthenticator {
        TokenAuthenticator(tokens: registry.tokens(vault: name, scope: .upload))
    }

    var davAuthenticator: TokenAuthenticator {
        TokenAuthenticator(tokens: registry.tokens(vault: name, scope: .dav))
    }
    /// The tokens of the remote agent (`<vault>/.note62d/acp`).
    var acpAuthenticator: TokenAuthenticator {
        TokenAuthenticator(tokens: registry.tokens(vault: name, scope: .acp))
    }
    let registry: TokenRegistry
    /// The folders the owner excluded from agents (the configuration).
    let excludedFolders: [String]
    /// What the vault reports to `/metrics`.
    let metrics = VaultMetrics()
    private let inotifyLimit: Int?
    let store: DAVStore
    let mcp: MCPEndpoint
    let calendar: CalendarEndpoint
    let dav: DAVEndpoint?
    /// What the tools of the vault are made of, also for the sessions of agents.
    let toolConfiguration: NoteToolsConfiguration
    /// Whether the connections of agents are sealed with the vault key (ADR 0014).
    let agentSecurity: AgentChannelSecurity
    let notify: NotifyEndpoint?
    let changes: ChangeLog
    /// The audit log of the writes of agents, outside of the vault (see ``VaultState``).
    let audit: AuditLog
    /// Where uploaded files are received before they move into the vault.
    let uploadDirectory: URL
    let writes: NoteWriteConfiguration
    let agentHistory: AgentHistory
    let guardRules: WriteGuard
    /// Cleans the history of locked notes, at most every two seconds, apart from the stream of events.
    let cleaner: HistoryCleaner
    private let log: @Sendable (String) -> Void

    /// - Parameters:
    ///   - vault: the opened vault (``NoteServer`` opens all of them first, to check them against each other).
    ///   - indexDirectory: where its index lives; no other vault may use the same one.
    ///   - stateDirectory: where its version history and audit log live; outside of every vault.
    init(
        configuration vaultConfiguration: VaultConfiguration, vault: Vault, indexDirectory: URL,
        stateDirectory: URL, server: ServerConfiguration, registry: TokenRegistry, uploads: UploadLinks,
        limiter: RateLimiter, extraTools: [MCPTool],
        inotifyLimit: Int? = WatchLimit.inotifyLimit(), encryptionPolicy: VaultEncryptionPolicy = .standard,
        log: @escaping @Sendable (String) -> Void
    ) throws {
        name = vaultConfiguration.name
        let prefix = server.vaults.count > 1 ? "[\(vaultConfiguration.name)] " : ""
        let log: @Sendable (String) -> Void = { log(prefix + $0) }
        self.log = log
        self.vault = vault
        index = try VaultIndex.open(vault: vault, directory: indexDirectory)
        indexer = VaultIndexer(vault: vault, index: index)
        state = ServerState()
        // Only the tokens of this vault are asked for (see the authenticators): a secret of another vault is just a
        // wrong secret here.
        let name = vaultConfiguration.name
        self.registry = registry
        excludedFolders = vaultConfiguration.excludedFolders
        self.inotifyLimit = inotifyLimit
        var notes = NoteToolsConfiguration(
            vault: vault, index: index, excludedFolders: vaultConfiguration.excludedFolders, linksNotes: false)
        notes.timeZone = server.timeZone
        toolConfiguration = notes
        changes = ChangeLog()
        // The root the vault resolved when it was opened (a link in the configuration is followed once, here).
        store = DAVStore(
            root: vault.rootURL, excludedFolders: vaultConfiguration.excludedFolders, log: log,
            commitLock: VaultState(directory: stateDirectory).writeLock)
        let vaultState = VaultState(directory: stateDirectory)
        agentHistory = AgentHistory(state: vaultState, maxBytes: Int64(server.limits.historyMaxBytes))
        guardRules = WriteGuard(vault: vault, excludedFolders: vaultConfiguration.excludedFolders, log: log)
        cleaner = HistoryCleaner()
        // The state folder must be usable: WebDAV writes take the lock of the vault in it, so a folder that cannot be
        // made would only show at the first write. Better a clear error at the start.
        do {
            try ProcessLock.prepare(vaultState.writeLock)
            try ProcessLock.prepare(vaultState.historyLock)
        } catch {
            throw ConfigurationError(
                "The state folder of the vault '\(vaultConfiguration.name)' cannot be used (set state_dir to a "
                    + "folder that can be written, on a local disk): \(error)")
        }
        audit = AuditLog(
            vault: vaultConfiguration.name, directory: stateDirectory, maxBytes: server.auditMaxBytes,
            keep: server.auditKeep)
        uploadDirectory = stateDirectory.appendingPathComponent("uploads", isDirectory: true)
        // What a crash left behind; nothing is being received yet.
        StagedUpload.removeLeftovers(in: uploadDirectory)
        var writes = NoteWriteConfiguration(
            notes: notes, serializer: DAVWriteSerializer(store: store),
            history: agentHistory, audit: audit)
        writes.log = log
        writes.uploadTool = UploadTool.name
        writes.moved = Self.indexHook(indexer)
        writes.writesPerMinute = server.limits.writesPerMinute
        writes.maxPendingProposals = server.limits.maxPendingProposals
        writes.maxPendingProposalBytes = server.limits.maxPendingProposalBytes
        let writeConfiguration = writes
        self.writes = writeConfiguration
        mcp = MCPEndpoint(
            tools: readOnlyNoteTools(notes) + habitTools(notes) + extraTools,
            writeTools: Self.writeTools(
                writeConfiguration, vault: name, uploads: uploads, audit: audit, limiter: limiter),
            info: MCPServerInfo(name: "note62d", title: "Note62", version: NoteServer.version),
            instructions: Self.serverInstructions,
            log: log)
        // Before WebDAV serves anything: a client that writes the file first then sees the server's.
        let fileID = ServerVaultID.ensure(in: vault, log: log)
        // Temporary files a crash left behind (WebDAV, an upload from another volume); nothing is being written yet.
        store.removeOrphanedTemporaryFiles()
        let offersAgents = !server.acp.agents(for: vaultConfiguration.name).isEmpty
        // The agent needs to know about the encryption even where the synchronization is served elsewhere.
        var transport = TransportMode.off
        if server.davEnabled || offersAgents {
            transport = Self.transport(
                of: vault, vaultConfiguration, state: stateDirectory, server: server, policy: encryptionPolicy,
                metrics: metrics, log: log)
        }
        agentSecurity = transport.agentSecurity
        if server.davEnabled {
            sharedID = ServerVaultID.shared(transport, fileID: fileID)
            (dav, notify) = Self.webDAV(
                vault: vault, store: store, changes: changes, server: server, transport: transport,
                offersAgents: offersAgents)
        } else {
            dav = nil
            notify = nil
            sharedID = fileID
        }
        // The links of the feed name the vault by the ID the clients adopt (#1026), never by this server's own
        // `vault.json` ID: with the encrypted transport or a file a client wrote first, no device has that one.
        calendar = CalendarEndpoint(
            feeds: server.feeds.filter { $0.vault == name || ($0.vault == nil && server.vaults.count == 1) },
            index: index, vaultID: sharedID,
            timeZone: server.timeZone, excludedFolders: vaultConfiguration.excludedFolders, state: state,
            access: NoteAccess(configuration: notes))
    }

    /// The write tools of a token; the address is the one of the vault as its client reaches it.
    private static func writeTools(
        _ writes: NoteWriteConfiguration, vault: String, uploads: UploadLinks, audit: AuditLog, limiter: RateLimiter
    ) -> @Sendable (AccessToken, String) -> [MCPTool] {
        { token, address in
            let actor = WriteActor(name: token.name, proposalsOnly: token.writeMode == .proposals)
            var tools = noteWriteTools(writes, actor: actor) + habitWriteTools(writes, actor: actor)
            // A token that only proposes cannot put a file anywhere.
            if token.writeMode == .direct, token.scopes.contains(.mcp) {
                let upload = UploadTool(
                    vault: vault, token: token, base: address, links: uploads, writes: writes, audit: audit,
                    limiter: limiter)
                tools.append(upload.tool())
            }
            return tools
        }
    }

    /// The mode of the encrypted transport (ADR 0008), decided by the files `note62d encryption init` made; what the
    /// start found is said in the log, a locked one loudly.
    private static func transport(  // swiftlint:disable:this function_parameter_count
        of vault: Vault, _ configuration: VaultConfiguration, state: URL, server: ServerConfiguration,
        policy: VaultEncryptionPolicy, metrics: VaultMetrics, log: @escaping @Sendable (String) -> Void
    ) -> TransportMode {
        let files = TransportFiles(state: state, keyFile: configuration.encryptionKeyFile)
        let settings = TransportSettings(
            // The mark in the vault outlives a lost state folder (`note62d encryption init` makes it).
            required: configuration.requiresEncryption || EncryptionMarker.isSet(in: vault.rootURL),
            headerWrites: configuration.encryptionHeaderWrites, policy: policy,
            headerWritesPerMinute: server.limits.writesPerMinute)
        let names = UnlistableNames(log: log) { metrics.unlistableNames($0) }
        let mode = TransportMode.load(files, settings: settings, unlistable: { names.note($0) }, log: log)
        switch mode {
        case .off: break
        case .encrypted:
            metrics.unlistableNames(0)
            log("encrypted transport: on (the clients see an encrypted store, the files stay readable here)")
        case .locked(let reason):
            // The reason names paths; it belongs to the log, the clients get a generic text.
            log(
                "ENCRYPTED TRANSPORT LOCKED: \(reason). The synchronization interface refuses every request until "
                    + "this is fixed (key file: \(files.keyFile.path)); it never falls back to a plain store.")
        }
        return mode
    }

    /// The WebDAV endpoint with the notifications of the vault.
    private static func webDAV(  // swiftlint:disable:this function_parameter_count
        vault: Vault, store: DAVStore, changes: ChangeLog, server: ServerConfiguration, transport: TransportMode,
        offersAgents: Bool
    ) -> (DAVEndpoint, NotifyEndpoint?) {
        let monitor = IgnoredPathsMonitor(vault: vault, store: store, changes: changes)
        var endpoint = DAVEndpoint(
            store: store, changes: changes, maxRequestBytes: server.maxRequestBytes, version: NoteServer.version,
            features: ["changes", "notify", "delete-if-empty"] + (offersAgents ? ["acp"] : []))
        endpoint.beforeChanges = { await monitor.refresh() }
        endpoint.beforeRootListing = { await monitor.refresh(force: true) }
        endpoint.transport = transport
        // A locked server refuses the whole synchronization interface, the notifications included.
        if case .locked = transport { return (endpoint, nil) }
        let notify = NotifyEndpoint(changes: changes, limit: server.limits.notifyConnectionsPerToken)
        endpoint.notify = notify
        return (endpoint, notify)
    }

    typealias MovedHook = @Sendable (LinkChangeReceipt, String, String) async -> Void

    /// What the index is told after `move_note`: the identities of tasks first, so that the watcher finds them when it
    /// indexes the rewritten notes (as the app does).
    private static func indexHook(_ indexer: VaultIndexer) -> MovedHook {
        { receipt, from, to in
            try? await indexer.recordRewrites(receipt)
            _ = try? await indexer.recordMove(from: from, to: to)
        }
    }

    /// Indexes the vault, then follows its changes until the task is cancelled. The watcher is armed before the
    /// first scan, so a change made during the scan is not lost (a `rescan` or the slow safety sync catches the rest).
    /// The folders of the vault (up to what decides), or nil when there is no limit of watches to look against.
    func folderCount() -> Int? {
        guard let limit = inotifyLimit, limit > 0 else { return nil }
        return WatchLimit.countFolders(under: vault.rootURL, cap: limit / 2 + 1)
    }

    /// - Parameter totalFolders: the folders of all vaults of the instance together; the limit of watches is shared.
    func indexAndWatch(totalFolders: Int? = nil) async {
        let indexer = indexer
        let state = state
        let log = log
        let metrics = metrics
        // Linux gives a user a limited number of watches; a vault that would take most of them is polled instead.
        let decision = WatchLimit.decide(folders: totalFolders ?? folderCount() ?? 0, limit: inotifyLimit)
        let watcher: any VaultWatcher
        switch decision {
        case .events:
            watcher = vault.makeWatcher()
            metrics.watcher("events")
        case .polling(let folders, let limit):
            watcher = vault.makeWatcher(backend: .polling(interval: 2))
            metrics.watcher("polling")
            log(
                "the vaults have \(folders)+ folders together and the limit of file watches (fs.inotify.max_user_watches) is "
                    + "\(limit): changes are looked for every 2 seconds instead (raise the limit to use events)")
        }
        await withTaskCancellationHandler {
            do {
                let stream = forgettingLockedNotes(in: changeFeed(of: try watcher.startStream()))
                // From here on the versions of the folders can be trusted for what others change; not any more once
                // the watcher is gone, whatever the reason (a failure, the end of the server).
                store.folderVersions.setFollowing(true)
                defer { store.folderVersions.setFollowing(false) }
                await cleaner.setWork { [self] in await forgetLockedNotesAtStart() }
                Task { await cleaner.request() }
                let markersTask = Task { await watchMarkers() }
                defer { markersTask.cancel() }
                let clock = ContinuousClock()
                let began = clock.now
                let report = try await indexer.sync()
                metrics.indexRan(seconds: Self.seconds(since: began, clock))
                log("index ready: \(report.added) added, \(report.updated) updated, \(report.removed) removed")
                await state.markReady()
                // Events can still be lost (the inotify watch limit, a network file system): compare the whole
                // vault now and then. A cheap run, it only looks at mtimes and sizes.
                let safety = Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(600))
                        if Task.isCancelled { break }
                        await cleaner.request()
                        let began = clock.now
                        if let report = try? await indexer.sync() {
                            metrics.indexRan(seconds: Self.seconds(since: began, clock))
                            if report.changedAnything {
                                // Something changed that the watcher did not tell: where is not known.
                                store.folderVersions.changedEverything()
                                await state.noteChange()
                            }
                        } else {
                            metrics.indexFailed()
                        }
                    }
                }
                defer { safety.cancel() }
                await indexer.follow(stream) { result in
                    switch result {
                    case .success(let report):
                        if report.changedAnything { Task { await state.noteChange() } }
                    case .failure(let error):
                        metrics.indexFailed()
                        log("index update failed: \(error)")
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                log("indexing failed: \(error)")
                metrics.indexFailed()
                await state.markFailed("\(error)")
                await changes.stopMonitoring()  // the watcher stops below: the log of changes is incomplete from now
            }
        } onCancel: {
            watcher.stop()
        }
        watcher.stop()
    }

    /// Passes the batches of the watcher on to the indexer and writes what they say into the log of changes
    /// (what the clients of WebDAV ask for). Only visible paths go in; the echo of a write made through WebDAV is not
    /// a change of its own; a `rescan` (events may have been lost) makes every cursor given out so far a `reset`.
    func changeFeed(of stream: AsyncStream<[VaultChange]>) -> AsyncStream<[VaultChange]> {
        guard dav != nil else { return stream }
        let (output, continuation) = AsyncStream<[VaultChange]>.makeStream(bufferingPolicy: .unbounded)
        let changes = changes
        let store = store
        let task = Task {
            for await batch in stream {
                var paths: [String] = []
                for change in batch {
                    switch change {
                    case .rescan:
                        await changes.invalidate()
                        store.folderVersions.changedEverything()
                    case .subtreeChanged(let path):
                        // A folder's version does not depend on what is below it: never an echo.
                        if store.isVisible(path) {
                            paths.append(path)
                            store.recordExternalChange(path, subtree: true)
                        }
                    case .changed(let path):
                        guard store.isVisible(path) else { continue }
                        let entry = try? await store.lookup(path)
                        if let entry, !entry.isDirectory, await changes.isEcho(path: path, etag: entry.etag) {
                            continue
                        }
                        paths.append(path)
                        store.recordExternalChange(path)
                    }
                }
                if !paths.isEmpty { await changes.record(paths) }
                continuation.yield(batch)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return output
    }

    /// A note that is locked later (by the owner, in the app) must not stay readable in the history of the server:
    /// when `X.md.n62lock` appears, the versions of `X.md` are removed (docs/13, docs/16). A report that says only
    /// "something below this folder changed" or "rescan" (events may have been lost) asks for a cleaning of the whole
    /// history, which runs apart from the stream of events (at most every two seconds, and always once more at the end
    /// of the window, so the last event is not lost). The markers of the protected folders are in `.note62`, which the
    /// watcher never reports, so their folder is looked at on every batch and every 15 seconds.
    func forgettingLockedNotes(in stream: AsyncStream<[VaultChange]>) -> AsyncStream<[VaultChange]> {
        let (output, continuation) = AsyncStream<[VaultChange]>.makeStream(bufferingPolicy: .unbounded)
        let history = agentHistory
        let log = log
        let cleaner = cleaner
        let markers = MarkerWatch(vault: vault)
        let task = Task {
            for await batch in stream {
                var everything = markers.changed()
                for change in batch {
                    switch change {
                    case .rescan, .subtreeChanged: everything = true
                    case .changed(let path) where path.lowercased().hasSuffix(Vault.lockedSuffix):
                        let key = NoteAccess.key(String(path.dropLast(Vault.lockedSuffix.count)))
                        do {
                            try await history.forget { NoteAccess.key($0) == key }
                        } catch {
                            log("history of a locked note could not be cleaned: \(error)")
                        }
                    case .changed: break
                    }
                }
                if everything { await cleaner.request() }
                continuation.yield(batch)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return output
    }

    /// Looks at the markers of the protected folders every 15 seconds and asks for a cleaning when they changed.
    func watchMarkers() async {
        let markers = MarkerWatch(vault: vault)
        _ = markers.changed()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(15))
            if Task.isCancelled { break }
            if markers.changed() { await cleaner.request() }
        }
    }

    /// Removes from the history the versions of every note that is locked or in a protected folder now. Nothing is
    /// removed unless it is certain: when the markers of the protected folders cannot be read, the cleaning is skipped
    /// and made again the next time (a failure that comes and goes must not cost the whole history).
    func forgetLockedNotesAtStart() async {
        do {
            let rules = guardRules
            let paths = try await agentHistory.paths()
            let locked: [String]
            do {
                locked = try rules.certainlyLocked(among: paths)
            } catch {
                log("the protected folders cannot be read, the history is not cleaned now: \(error)")
                return
            }
            guard !locked.isEmpty else { return }
            let set = Set(locked)
            let removed = try await agentHistory.forget { set.contains($0) }
            log("removed \(removed) version(s) of notes that are locked now from the history")
        } catch {
            log("history of locked notes could not be cleaned: \(error)")
        }
    }

    private static func seconds(since start: ContinuousClock.Instant, _ clock: ContinuousClock) -> Double {
        let elapsed = start.duration(to: clock.now)
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    func synchronize() async throws {
        let clock = ContinuousClock()
        let began = clock.now
        _ = try await indexer.sync()
        metrics.indexRan(seconds: Self.seconds(since: began, clock))
        await state.markReady()
    }
}
