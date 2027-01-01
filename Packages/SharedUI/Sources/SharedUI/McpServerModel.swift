import AgentKit
import Foundation
import IndexKit
import MCPKit
import Observation
import SyncKit
import VaultKit

/// The MCP server of the app (docs/08): the switch in the settings, the token, the port and the vault the
/// server works on. The server itself and its rules are in MCPKit; this is the state the settings show.
///
/// The server follows the vault of a window: the window whose vault has an index and was in front last. It reads
/// through the index that window keeps current, so the answers follow the notes without a copy of their own. While no
/// window is open, it serves the vault opened last (``modelWithoutWindow``).
@MainActor
@Observable
public final class McpServerModel {
    /// What the settings show about the access of the programs outside the app (the server may run for the agents of
    /// the app while this is `off`, #909).
    public enum State: Equatable, Sendable {
        case off
        case running(port: UInt16)
        /// The server could not start or the token could not be stored (the reason is a system text).
        case failed(Failure)
    }

    public enum Failure: Equatable, Sendable {
        case tokenStore(String)
        case cannotListen(port: UInt16, reason: String)
    }

    public static let enabledKey = "mcpServerEnabled"
    public static let portKey = "mcpServerPort"
    /// The lowest port the settings accept (the ports below are reserved for the system).
    public static let minimumPort: UInt16 = 1_024

    public private(set) var state = State.off
    /// Grows with every change an agent session notices only in a new one (the port, a new token; not the switch for
    /// external programs, #909): the panels compare what their session got (#872).
    public private(set) var configurationRevision = 0
    /// How many ACP sessions of the conversations in the panels are running: the settings note that a change applies
    /// to a new conversation only while there is one (#872).
    public private(set) var agentSessions = 0

    /// Makes `panel` report its ACP sessions to ``noteAgentSession(started:)``; returns the panel.
    public func track(_ panel: AgentPanelModel) -> AgentPanelModel {
        panel.acpSessionObserver = { [weak self] started in self?.noteAgentSession(started: started) }
        return panel
    }

    /// A panel reports that its ACP session started or ended.
    public func noteAgentSession(started: Bool) {
        agentSessions = max(0, agentSessions + (started ? 1 : -1))
    }
    public private(set) var isEnabled: Bool
    /// The port the server listens on (or will, when it is turned on).
    public private(set) var port: UInt16
    /// The name of the vault the server serves, `nil` while none is open or indexed.
    public private(set) var servedVaultName: String?
    /// The token, `nil` until the server was turned on for the first time.
    public private(set) var token: String?
    /// The programs with a token of their own (`McpClients.swift`).
    public internal(set) var clients: [McpClient]
    /// Their tokens, as far as they were read from the Keychain.
    var clientTokens: [UUID: String] = [:]
    @ObservationIgnored let clientStores: any McpClientTokenStores

    /// Opens (or gives, when it is open already) the vault opened last for a run without a window; `nil` while a window
    /// is open and when there is no such vault. The host sets it (the icon in the menu bar on the Mac).
    @ObservationIgnored public var modelWithoutWindow: (@MainActor () async -> AppModel?)?
    /// The latest request for that vault; a window that comes up ends it.
    @ObservationIgnored var windowlessRequest: UUID?

    /// Folders the user excluded from agents; the server does not return them (docs/08, "Soukromí"). The app
    /// follows the agent settings with ``follow(_:)``; tests set this directly.
    @ObservationIgnored public var excludedFolders: @MainActor (VaultSession) -> [String] = { _ in [] }

    /// Whether agents may change the vault of a session through the server (Settings › Agent). On unless the app says
    /// otherwise with ``follow(_:)``; tests set this directly.
    @ObservationIgnored public var writesAllowed: @MainActor (VaultSession) -> Bool = { _ in true }
    /// The folder the history and the audit log of the writes go to (`Application Support`); `nil` without one: the
    /// server then only reads.
    @ObservationIgnored public var supportDirectory: URL? =
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    @ObservationIgnored private let serializer = LocalWriteSerializer()
    /// What the windows of one vault share of the write tools: the gate, the limit of writes, the audit log and the
    /// history (by vault, not by window: two windows of one vault write the same files).
    @ObservationIgnored private var writeBases: [UUID: NoteWriteConfiguration] = [:]
    /// The windows whose notes being locked are followed (the history of the agent forgets them).
    @ObservationIgnored private var lockObserved: [ObjectIdentifier: WeakSession] = [:]

    @ObservationIgnored private let store: any MCPTokenStore
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored private var server: LocalMCPServer?
    @ObservationIgnored var attached: (owner: ObjectIdentifier, session: WeakSession)?
    /// The vault served now is the one of ``modelWithoutWindow``: any window ends that.
    @ObservationIgnored var servesWithoutWindow = false
    /// What the server was given last, so that the same vault is not handed over again (that would end the
    /// sessions of the clients every time a window comes to the front).
    @ObservationIgnored private var applied: AppliedVault?
    @ObservationIgnored private weak var followedSettings: AgentSettingsModel?

    /// What the server is given for a vault: the write tools (when writing is allowed) and what to compare with.
    private struct Served {
        var writes: NoteWriteConfiguration?
        var applied: AppliedVault
    }

    private struct AppliedVault: Equatable {
        var session: ObjectIdentifier
        var index: ObjectIdentifier
        var excluded: [String]
        var writes: Bool
        /// The embedding model arrives after the index (it is loaded in the background).
        var hasEmbedder: Bool
        var attachmentText: Bool
    }

    /// The token an agent of one vault holds: it reaches that vault whichever window is in front.
    private struct Scope {
        var token: String
        weak var session: VaultSession?
        var applied: AppliedVault?
    }

    @ObservationIgnored private var scopes: [ObjectIdentifier: Scope] = [:]

    struct WeakSession {
        weak var value: VaultSession?
    }

    public init(
        store: any MCPTokenStore, clientStores: any McpClientTokenStores = InMemoryMcpClientTokenStores(),
        defaults: UserDefaults = .standard
    ) {
        self.store = store
        self.clientStores = clientStores
        self.defaults = defaults
        clients = Self.storedClients(defaults)
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        let saved = defaults.integer(forKey: Self.portKey)
        port = UInt16(exactly: saved).flatMap { $0 >= Self.minimumPort ? $0 : nil } ?? LocalMCPServer.defaultPort
    }

    /// Uses the folders excluded from agents in the settings of the agent (docs/08): the same list the agent panel
    /// uses. A change of the list reaches a running server at once.
    public func follow(_ settings: AgentSettingsModel) {
        guard followedSettings !== settings else { return }
        followedSettings = settings
        excludedFolders = { [weak settings] session in
            settings?.settings(for: session.vault.id).excludedFolders ?? []
        }
        writesAllowed = { [weak settings] session in
            settings?.settings(for: session.vault.id).allowsMCPWrites ?? true
        }
        observeExcludedFolders()
        applyVault()
    }

    private func observeExcludedFolders() {
        guard let settings = followedSettings else { return }
        withObservationTracking {
            _ = settings.settings.excludedFolders
            _ = settings.settings.allowsMCPWrites
            _ = settings.overrideRevision
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.applyVault()
                self?.observeExcludedFolders()
            }
        }
    }

    /// The sessions whose embedder is being followed (one pending observation each).
    @ObservationIgnored private var observedEmbedders: Set<ObjectIdentifier> = []

    /// `search_notes` in the `semantic` mode needs the embedding model, which a session loads some time after its
    /// index is open and drops when the search by meaning is switched off: the server gets the vault again whenever
    /// the model or the setting changes.
    private func observeEmbedder(of session: VaultSession) {
        let id = ObjectIdentifier(session)
        guard observedEmbedders.insert(id).inserted else { return }
        withObservationTracking {
            _ = session.embedder
            _ = session.enrichment
            _ = session.readsAttachments
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.observedEmbedders.remove(id)
                self?.applyVault()
            }
        }
    }

    // MARK: Switching on and off
    //
    // The switch (`isEnabled`) is the access of the programs outside the app (Claude Code, Claude Desktop): the shared
    // token and the vault in front. The agents of the app get the server whatever it says (#909): it starts when a
    // session needs it, with their scoped tokens only, and stops when the last of them ended with the switch off.

    /// Starts the server when the user left it on in the last run. Does nothing when it is off or runs already.
    public func startIfEnabled() {
        guard isEnabled, !servesExternalPrograms else { return }
        start()
    }

    /// Opens (or closes) the server to the programs outside the app. The sessions of the agents of the app keep their
    /// tokens either way, so nothing a running session got changes (no ``configurationRevision``).
    public func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled || (enabled && !servesExternalPrograms) else { return }
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.enabledKey)
        if enabled {
            start()
            windowsDidChange()
        } else {
            stop()
        }
    }

    /// Changes the port; a running server moves to it (the agents of the app get new tokens in a new conversation).
    /// Ports below ``minimumPort`` are refused.
    @discardableResult
    public func setPort(_ newPort: UInt16) -> Bool {
        guard newPort >= Self.minimumPort else { return false }
        port = newPort
        configurationRevision += 1
        defaults.set(Int(newPort), forKey: Self.portKey)
        if server != nil { shutDown() }
        // Also after a start that failed (the old port was taken): the switch is on, so the server tries the new port.
        if isEnabled { start() }
        return true
    }

    /// A new token. Clients with the old one are refused from now on, so their configuration has to be updated.
    public func regenerateToken() {
        let fresh = MCPToken.generate()
        do {
            try store.setToken(fresh)
        } catch {
            state = .failed(.tokenStore(Self.message(error)))
            return
        }
        token = fresh
        // Everything handed out under the old token is revoked: the agents get new tokens in their next `session/new`.
        revokeAllScopes()
        server?.setToken(isEnabled ? fresh : nil)
        configurationRevision += 1
        applyVault()
    }

    /// Whether the programs outside the app are let in now (the switch is on and the server runs).
    var servesExternalPrograms: Bool {
        if case .running = state { return true }
        return false
    }

    /// The server as the clients see it (`McpClients.swift`).
    var externalServer: LocalMCPServer? { server }

    /// Opens the server to the programs outside the app: the shared token from the store (a new one the first time).
    private func start() {
        let current: String
        do {
            if let stored = try store.token(), !stored.isEmpty {
                current = stored
            } else {
                current = MCPToken.generate()
                try store.setToken(current)
            }
        } catch {
            state = .failed(.tokenStore(Self.message(error)))
            return
        }
        token = current
        guard let server = launch() else { return }
        server.setToken(current)
        applied = nil
        state = .running(port: server.port ?? port)
        loadClientTokens()
        applyClients()
        applyVault()
    }

    /// Closes the server to the programs outside the app. The agents of the app keep their tokens; the port closes
    /// only when none of them is left.
    private func stop() {
        server?.setToken(nil)
        server?.setVault(nil)
        applied = nil
        state = .off
        applyClients()
        endServingWithoutWindow()
        servedVaultName = nil
        applyVault()
    }

    /// The running server, started without a shared token when there is none (an agent of the app needs it, or the
    /// switch was turned on); `nil` when it cannot listen.
    private func launch() -> LocalMCPServer? {
        if let server { return server }
        let server = LocalMCPServer(token: nil, port: port)
        do {
            try server.start()
        } catch let error as LoopbackListenerError {
            if isEnabled, case .cannotListen(let port, let reason) = error {
                state = .failed(.cannotListen(port: port, reason: reason))
            }
            return nil
        } catch {
            return nil
        }
        self.server = server
        applied = nil
        scopes.removeAll()
        return server
    }

    /// Stops the server: every token ends and the port closes.
    private func shutDown() {
        revokeAllScopes()
        server?.stop()
        server = nil
        applied = nil
        servedVaultName = nil
    }

    static func message(_ error: Error) -> String {
        (error as? MCPTokenStoreError)?.message ?? (error as NSError).localizedDescription
    }

    // MARK: The vault

    /// Tells the server which vault a window shows. A window with a vault that has an index becomes the served
    /// one; a window without (closed vault, index not open yet) lets go of the server only when it was serving it.
    /// Call it when the vault or its index of the window changes and when the window comes to the front.
    ///
    /// A window in the background (`isForeground: false`, e.g. its index finished opening late) never takes the
    /// server from another window; it attaches only when nothing is served or it is the served window already.
    public func attach(session: VaultSession?, owner: AnyObject, isForeground: Bool = true) {
        let id = ObjectIdentifier(owner)
        endServingWithoutWindow()
        if let session, session.index != nil {
            if isForeground || attached == nil || attached?.owner == id {
                attached = (id, WeakSession(value: session))
            }
            // The versions an agent kept stay protected when a note is locked, whether or not the server runs or
            // writes now (the server may have been switched off after it wrote).
            if let support = supportDirectory {
                followLocks(
                    of: session,
                    history: AgentVaultHistory(
                        directory: VaultSupportFolders.history(applicationSupport: support, vaultID: session.vault.id)))
            }
        } else if attached?.owner == id {
            attached = nil
        }
        applyVault()
    }

    /// A window is going away.
    /// - Parameter staysOpen: its vault goes on without a window (``WindowlessVault``). When it is the served one, the
    ///   clients notice nothing.
    public func detach(owner: AnyObject, staysOpen: Bool = false) {
        if staysOpen, goesOnWithoutWindow(owner) { return }
        if attached?.owner == ObjectIdentifier(owner) { attached = nil }
        // The window may have served an agent without serving the endpoint: its vault is gone with it.
        applyVault()
        windowsDidChange()
    }

    func applyVault() {
        guard let server else { return }
        applyScopes(to: server)
        // With the switch off nobody gets the vault in front; the server lives only as long as an agent of the app.
        guard isEnabled else {
            if scopes.isEmpty { shutDown() }
            return
        }
        if let session = attached?.session.value, let index = session.index {
            observeEmbedder(of: session)
            let (configuration, served) = configuration(for: session, index: index)
            guard served.applied != applied else { return }
            applied = served.applied
            server.setVault(configuration, writes: served.writes)
            servedVaultName = session.vault.name
        } else {
            guard applied != nil || servedVaultName != nil else { return }
            applied = nil
            server.setVault(nil)
            servedVaultName = nil
        }
    }

    private func configuration(
        for session: VaultSession, index: VaultIndex
    ) -> (NoteToolsConfiguration, Served) {
        let excluded = excludedFolders(session)
        let writing = writesAllowed(session) && supportDirectory != nil
        let now = AppliedVault(
            session: ObjectIdentifier(session), index: ObjectIdentifier(index), excluded: excluded, writes: writing,
            hasEmbedder: session.embedder != nil, attachmentText: session.readsAttachments)
        var configuration = NoteToolsConfiguration(vault: session.vault, index: index, excludedFolders: excluded)
        configuration.embedder = session.embedder
        configuration.searchesAttachmentText = now.attachmentText
        configuration.followFavoriteOrder(in: defaults)
        let writes = writing ? writeConfiguration(for: session, notes: configuration) : nil
        return (configuration, Served(writes: writes, applied: now))
    }

    /// What the write tools need for the vault of `session`: its live vault and index, the version history and the
    /// audit log in the folder of the vault in Application Support. An index that has to hear of a move is told by
    /// the session, so the identity of the tasks that were rewritten stays.
    private func writeConfiguration(
        for session: VaultSession, notes: NoteToolsConfiguration
    ) -> NoteWriteConfiguration? {
        guard let support = supportDirectory else { return nil }
        let vault = session.vault
        // The gate, the limit of writes, the audit log and the history are made once for each vault: its clients and
        // agents share them whatever window serves them and however often the notes configuration is made again.
        let history = AgentVaultHistory(
            directory: VaultSupportFolders.history(applicationSupport: support, vaultID: vault.id))
        var writes =
            writeBases[vault.id]
            ?? NoteWriteConfiguration(
                notes: notes, serializer: serializer, history: history,
                audit: AgentWriteAudit(
                    directory: VaultSupportFolders.root(applicationSupport: support, vaultID: vault.id),
                    vault: vault.name))
        // The app gives the notes agents write a stable ID (docs/02); note62d does not.
        writes.assignsStableIDs = true
        writeBases[vault.id] = writes
        writes.notes = notes
        // What is specific to a window: its index and its editors.
        writes.moved = { [weak session] receipt, from, to in
            // The versions of the notes follow them, whether or not a window has an index.
            await history.moved([(from, to)] + receipt.moves.map { ($0.from, $0.to) })
            guard let indexer = await MainActor.run(body: { session?.indexer }) else { return }
            try? await indexer.recordRewrites(receipt)
            _ = try? await indexer.recordMove(from: from, to: to)
        }
        // What is typed in the open note is saved before a tool moves or deletes it: an editor that is left behind
        // would write the note back to its old place.
        writes.settle = { [weak session] paths in
            await MainActor.run { session?.settleBeforeAgentWrite(paths) }
        }
        // The plan of a move reads the files and the notes that use an attachment decide whether it goes along, so what
        // is typed in every window of the vault is saved first (or the move waits).
        writes.settleVault = { [weak session] in
            await MainActor.run { session?.allWindowsAreSaved() ?? true }
        }
        writes.takeCaptures(for: session)
        followLocks(of: session, history: history)
        return writes
    }

    /// The plain text an agent's write kept must not outlive the password protection of the note (docs/16): the versions
    /// are forgotten when the window locks the note, and the notes that are locked already are swept once.
    private func followLocks(of session: VaultSession, history: AgentVaultHistory) {
        lockObserved = lockObserved.filter { $0.value.value != nil }
        let key = ObjectIdentifier(session)
        guard lockObserved[key]?.value !== session else { return }
        lockObserved[key] = WeakSession(value: session)
        _ = session.addProtectionStep { paths in try await history.forgetAgentVersionsOrThrow(of: paths) }
        let vault = session.vault
        Task { await history.forgetAgentVersionsOfLockedNotes(in: vault) }
    }

    /// Keeps the scoped tokens of the agents current: each serves the vault it was made for, and ends with it.
    private func applyScopes(to server: LocalMCPServer) {
        for (key, var scope) in scopes {
            guard let session = scope.session, ObjectIdentifier(session) == key, !session.isStopped,
                let index = session.index
            else {
                server.setScopedVault(token: scope.token, nil)
                scopes[key] = nil
                continue
            }
            observeEmbedder(of: session)
            let (configuration, served) = configuration(for: session, index: index)
            guard served.applied != scope.applied else { continue }
            scope.applied = served.applied
            scopes[key] = scope
            server.setScopedVault(token: scope.token, configuration, writes: served.writes)
        }
    }

    /// Ends the token of the agents of `session` (the vault is closed or the agent panel is going away).
    public func revokeScope(for session: VaultSession) {
        guard let scope = scopes.removeValue(forKey: ObjectIdentifier(session)) else { return }
        server?.setScopedVault(token: scope.token, nil)
        applyVault()
    }

    private func revokeAllScopes() {
        for scope in scopes.values { server?.setScopedVault(token: scope.token, nil) }
        scopes.removeAll()
    }

    /// The token of the agents of `session`: made on first use, the same afterwards.
    private func scopedToken(for session: VaultSession, on server: LocalMCPServer) -> String {
        let key = ObjectIdentifier(session)
        if let scope = scopes[key] {
            if scope.session === session, !session.isStopped { return scope.token }
            // The key belongs to a session that is gone (its address was reused): its token ends.
            server.setScopedVault(token: scope.token, nil)
            scopes[key] = nil
        }
        scopes[key] = Scope(token: MCPToken.generate(), session: session, applied: nil)
        applyScopes(to: server)
        return scopes[key]?.token ?? ""
    }

    // MARK: What the clients need

    /// How a program outside the app reaches the server (URL and the shared token); `nil` while the switch is off.
    public var serverDescription: MCPServerDescription? { server?.description }

    /// The MCP servers to hand to an agent in `session/new` of the ACP client (docs/08), for the vault of
    /// `session`. The switch for external programs does not matter (#909): the server starts for the agent when it does
    /// not run. Empty when the vault has no index, when the port cannot be opened and when the agent does not speak MCP
    /// over HTTP and there is no bridge. The agent gets a token of its own vault: it keeps reaching that vault (and no
    /// other, through MCP) when another window comes to the front, which a token of the shared endpoint would not
    /// guarantee.
    ///
    /// An agent that does not announce HTTP gets the server as a command instead (stdio is what every agent has to
    /// support): the bridge bundled in the app (`bridgeExecutable`) forwards the lines of the agent to the server. The
    /// address and the token go in the environment of the command, not in its arguments (any process reads those).
    /// Without a bridge (a build that does not bundle one) such an agent gets nothing.
    public func acpServers(for session: VaultSession, capabilities: ACPAgentCapabilities) -> [ACPMCPServer] {
        guard session.index != nil, !session.isStopped else { return [] }
        if !capabilities.mcpHTTP && bridgeExecutable == nil { return [] }
        guard let server = launch() else { return [] }
        let token = scopedToken(for: session, on: server)
        guard !token.isEmpty, let description = server.description(scopedToken: token) else {
            applyVault()
            return []
        }
        if capabilities.mcpHTTP {
            return [
                .http(
                    name: description.name, url: description.url.absoluteString,
                    headers: ["Authorization": description.authorizationHeader])
            ]
        }
        guard let bridgeExecutable else { return [] }
        return [
            .stdio(
                name: description.name, command: bridgeExecutable.path, args: [],
                env: [
                    Self.bridgeURLVariable: description.url.absoluteString, Self.bridgeTokenVariable: description.token,
                ])
        ]
    }

    /// The bridge to hand to agents that cannot connect over HTTP: the executable bundled in the app (`nil` in a build
    /// without one, and in tests that do not need it).
    @ObservationIgnored public var bridgeExecutable: URL?

    /// The environment variables the bridge reads (`Tools/note62-mcp-bridge`).
    public static let bridgeURLVariable = "NOTE62_MCP_URL"
    public static let bridgeTokenVariable = "NOTE62_MCP_TOKEN"

    /// The configuration to paste into `client`. With `revealToken` off the token is replaced by a placeholder
    /// (the text for the screen); the text to copy always has the real one.
    public func clientConfiguration(for client: MCPServerDescription.Client, revealToken: Bool = true) -> String? {
        guard let description = serverDescription else { return nil }
        let text = description.clientConfiguration(for: client)
        guard !revealToken else { return text }
        return text.replacingOccurrences(of: description.token, with: Self.hiddenToken)
    }

    public static let hiddenToken = "••••••••••••••••••••"
}
