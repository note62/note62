import Foundation
import IndexKit
import MCPKit
import VaultKit

/// Everything of one vault: the vault, its index, state, MCP sessions, calendar cache, WebDAV store and change log.
/// Nothing in here is shared with another vault (docs/13, "Více vaultů"): a request of one vault can neither see
/// nor change what belongs to another, and a vault that fails to index leaves the others running.
final class VaultService: Sendable {
    let name: String
    let vault: Vault
    let index: VaultIndex
    let state: ServerState
    let authenticator: TokenAuthenticator
    let mcp: MCPEndpoint
    let calendar: CalendarEndpoint
    let dav: DAVEndpoint?
    let changes: ChangeLog
    private let log: @Sendable (String) -> Void

    init(
        configuration vaultConfiguration: VaultConfiguration, server: ServerConfiguration, extraTools: [MCPTool],
        log: @escaping @Sendable (String) -> Void
    ) throws {
        name = vaultConfiguration.name
        let prefix = server.vaults.count > 1 ? "[\(vaultConfiguration.name)] " : ""
        let log: @Sendable (String) -> Void = { log(prefix + $0) }
        self.log = log
        let root = URL(fileURLWithPath: vaultConfiguration.path, isDirectory: true)
        let manifest = root.appendingPathComponent(".note62/vault.json").path
        if !server.allowInit && !FileManager.default.fileExists(atPath: manifest) {
            throw ConfigurationError(
                "\(vaultConfiguration.path) is not a Note62 vault (no .note62/vault.json). "
                    + "Open it in Note62 first or set allow_init.")
        }
        vault = try Vault.open(at: root)
        index = try VaultIndex.open(
            vault: vault,
            directory: vaultConfiguration.indexDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) })
        state = ServerState()
        // Only the tokens of this vault: a secret of another vault is just a wrong secret here.
        let name = vaultConfiguration.name
        authenticator = TokenAuthenticator(tokens: server.tokens.filter { $0.opens(name) })
        var notes = NoteToolsConfiguration(
            vault: vault, index: index, excludedFolders: vaultConfiguration.excludedFolders)
        notes.timeZone = server.timeZone
        mcp = MCPEndpoint(
            tools: readOnlyNoteTools(notes) + extraTools,
            info: MCPServerInfo(name: "note62d", title: "Note62", version: NoteServer.version),
            instructions: """
                Access to a Note62 vault of Markdown notes. Use search_notes to find notes, read_note to read one \
                (long notes come in parts), list_notes to browse folders, get_backlinks for links between notes and \
                list_tasks for the tasks. Locked notes cannot be read.
                """,
            log: log)
        calendar = CalendarEndpoint(
            feeds: server.feeds.filter { $0.vault == name || ($0.vault == nil && server.vaults.count == 1) },
            index: index, vaultName: vault.name,
            timeZone: server.timeZone, excludedFolders: vaultConfiguration.excludedFolders, state: state,
            access: NoteAccess(configuration: notes))
        changes = ChangeLog()
        dav =
            server.davEnabled
            ? DAVEndpoint(
                store: DAVStore(root: root, excludedFolders: vaultConfiguration.excludedFolders), changes: changes,
                maxRequestBytes: server.maxRequestBytes, version: NoteServer.version, features: ["changes"])
            : nil
    }

    /// Indexes the vault, then follows its changes until the task is cancelled. The watcher is armed before the
    /// first scan, so a change made during the scan is not lost (a `rescan` or the slow safety sync catches the rest).
    func indexAndWatch() async {
        let indexer = VaultIndexer(vault: vault, index: index)
        let watcher = vault.makeWatcher()
        let state = state
        let log = log
        await withTaskCancellationHandler {
            do {
                let stream = try watcher.startStream()
                let report = try await indexer.sync()
                log("index ready: \(report.added) added, \(report.updated) updated, \(report.removed) removed")
                await state.markReady()
                // Events can still be lost (the inotify watch limit, a network file system): compare the whole
                // vault now and then. A cheap run, it only looks at mtimes and sizes.
                let safety = Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(600))
                        if Task.isCancelled { break }
                        if let report = try? await indexer.sync(), report.changedAnything { await state.noteChange() }
                    }
                }
                defer { safety.cancel() }
                await indexer.follow(stream) { result in
                    switch result {
                    case .success(let report):
                        if report.changedAnything { Task { await state.noteChange() } }
                    case .failure(let error):
                        log("index update failed: \(error)")
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                log("indexing failed: \(error)")
                await state.markFailed("\(error)")
            }
        } onCancel: {
            watcher.stop()
        }
        watcher.stop()
    }

    func synchronize() async throws {
        _ = try await VaultIndexer(vault: vault, index: index).sync()
        await state.markReady()
    }
}
