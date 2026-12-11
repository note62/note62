import Foundation
import IndexKit
import MCPKit
import Observation
import VaultKit

/// The MCP server of the app (docs/08): the switch in the settings, the token, the port and the vault the
/// server works on. The server itself and its rules are in MCPKit; this is the state the settings show.
///
/// The server follows the vault of a window: the window whose vault has an index and was in front last. It reads
/// through the index that window keeps current, so the answers follow the notes without a copy of their own.
@MainActor
@Observable
public final class McpServerModel {
    /// What the settings show about the server.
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
    public private(set) var isEnabled: Bool
    /// The port the server listens on (or will, when it is turned on).
    public private(set) var port: UInt16
    /// The name of the vault the server serves, `nil` while none is open or indexed.
    public private(set) var servedVaultName: String?
    /// The token, `nil` until the server was turned on for the first time.
    public private(set) var token: String?

    /// Folders the user excluded from agents; the server does not return them (docs/08, "Soukromí"). The app
    /// fills this from the vault settings, once they have the list.
    @ObservationIgnored public var excludedFolders: @MainActor (VaultSession) -> [String] = { _ in [] }

    @ObservationIgnored private let store: any MCPTokenStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var server: LocalMCPServer?
    @ObservationIgnored private var attached: (owner: ObjectIdentifier, session: WeakSession)?

    private struct WeakSession {
        weak var value: VaultSession?
    }

    public init(store: any MCPTokenStore, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        let saved = defaults.integer(forKey: Self.portKey)
        port = UInt16(exactly: saved).flatMap { $0 >= Self.minimumPort ? $0 : nil } ?? LocalMCPServer.defaultPort
    }

    // MARK: Switching on and off

    /// Starts the server when the user left it on in the last run. Does nothing when it is off or runs already.
    public func startIfEnabled() {
        guard isEnabled, server == nil else { return }
        start()
    }

    public func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled || (enabled && server == nil) else { return }
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.enabledKey)
        if enabled { start() } else { stop() }
    }

    /// Changes the port; a running server moves to it. Ports below ``minimumPort`` are refused.
    @discardableResult
    public func setPort(_ newPort: UInt16) -> Bool {
        guard newPort >= Self.minimumPort else { return false }
        port = newPort
        defaults.set(Int(newPort), forKey: Self.portKey)
        if isEnabled {
            stop()
            start()
        }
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
        server?.setToken(fresh)
    }

    private func start() {
        do {
            let current: String
            if let stored = try store.token(), !stored.isEmpty {
                current = stored
            } else {
                current = MCPToken.generate()
                try store.setToken(current)
            }
            token = current
            let server = LocalMCPServer(token: current, port: port)
            let actual = try server.start()
            self.server = server
            state = .running(port: actual)
            applyVault()
        } catch let error as LoopbackListenerError {
            server = nil
            if case .cannotListen(let port, let reason) = error {
                state = .failed(.cannotListen(port: port, reason: reason))
            }
        } catch {
            server = nil
            state = .failed(.tokenStore(Self.message(error)))
        }
    }

    private func stop() {
        server?.stop()
        server = nil
        state = .off
        servedVaultName = nil
    }

    private static func message(_ error: Error) -> String {
        (error as? MCPTokenStoreError)?.message ?? (error as NSError).localizedDescription
    }

    // MARK: The vault

    /// Tells the server which vault a window shows. A window with a vault that has an index becomes the served
    /// one; a window without (closed vault, index not open yet) lets go of the server only when it was serving it.
    /// Call it when the vault or its index of the window changes and when the window comes to the front.
    public func attach(session: VaultSession?, owner: AnyObject) {
        let id = ObjectIdentifier(owner)
        if let session, session.index != nil {
            attached = (id, WeakSession(value: session))
        } else if attached?.owner == id {
            attached = nil
        }
        applyVault()
    }

    /// A window is going away.
    public func detach(owner: AnyObject) {
        guard attached?.owner == ObjectIdentifier(owner) else { return }
        attached = nil
        applyVault()
    }

    private func applyVault() {
        guard let server else { return }
        if let session = attached?.session.value, let index = session.index {
            server.setVault(
                NoteToolsConfiguration(vault: session.vault, index: index, excludedFolders: excludedFolders(session)))
            servedVaultName = session.vault.name
        } else {
            server.setVault(nil)
            servedVaultName = nil
        }
    }

    // MARK: What the clients need

    /// How a client reaches the server (URL and token); `nil` while the server is off. This is what the ACP
    /// client passes to an agent in `session/new` (docs/08): see ``MCPServerDescription/acpServer``.
    public var serverDescription: MCPServerDescription? { server?.description }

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
