import Foundation
import MCPKit

/// What the instance needs for the remote ACP agents (docs/13): the limits of connections, where the working copies are
/// made, the environment the agents are given and the agents that are running now (so they can all be ended when
/// the server stops).
final class ACPHost: @unchecked Sendable {
    let configuration: ACPConfiguration
    let environment: [String: String]
    let workDirectory: URL
    let perToken: ConnectionLimiter
    let overall: ConnectionLimiter
    let log: @Sendable (String) -> Void
    private let running = ACPRunning()
    /// How often a session looks at whether its token is still valid.
    var recheckInterval: Duration = .seconds(5)
    /// Told the resources object of every session (a test watches that it is released).
    var resourcesObserver: (@Sendable (AnyObject) -> Void)?

    /// - Parameters:
    ///   - vaultRoots: the folders of the vaults; the folder of the working copies must not lie in one of them.
    ///   - environment: the environment of the server, from which agents get a short list of variables.
    init(
        configuration: ACPConfiguration, vaultRoots: [URL], environment: [String: String],
        log: @escaping @Sendable (String) -> Void
    ) throws {
        self.configuration = configuration
        self.environment = environment
        self.log = log
        perToken = ConnectionLimiter(limit: configuration.connectionsPerToken)
        overall = ConnectionLimiter(limit: configuration.connections)
        let folder = configuration.workDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
        workDirectory = folder ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        guard configuration.isEnabled else { return }
        let work = NoteServer.canonicalComponents(workDirectory)
        for root in vaultRoots where work.starts(with: NoteServer.canonicalComponents(root)) {
            throw ConfigurationError(
                "The folder of the working copies of agents (\(workDirectory.path)) lies inside a vault. Set "
                    + "[acp] work_dir to a folder outside of every vault.")
        }
        if !configuration.agents.isEmpty {
            log("agents run with the rights of the user of this server and can reach whatever that user can (docs/13)")
        }
        let stale = ACPWorkingCopy.removeStale(in: workDirectory)
        if stale.removed > 0 { log("removed \(stale.removed) working copies left by an earlier run") }
        if stale.failed > 0 { log("\(stale.failed) working copies left by an earlier run could not be removed") }
    }

    var isEnabled: Bool { configuration.isEnabled }

    /// A place for a connection of `token` among its own and among all connections, or nil when either is full.
    func reserve(_ token: String) async -> [ConnectionLimiter.Reservation]? {
        guard let own = await perToken.reserve(token) else { return nil }
        guard let all = await overall.reserve("*") else {
            await perToken.release(own)
            return nil
        }
        return [own, all]
    }

    func activate(_ reservations: [ConnectionLimiter.Reservation]) async -> Bool {
        guard await perToken.activate(reservations[0]) else { return false }
        guard await overall.activate(reservations[1]) else {
            await perToken.release(reservations[0])
            return false
        }
        return true
    }

    func release(_ reservations: [ConnectionLimiter.Reservation]) async {
        await perToken.release(reservations[0])
        await overall.release(reservations[1])
    }

    // MARK: Running agents

    func sessionBegan() { running.began() }
    func sessionEnded() { running.ended() }
    func register(_ process: AgentProcess) -> UUID { running.add(process) }
    func unregister(_ id: UUID) { running.remove(id) }

    /// Ends every agent that is running now (the server is stopping).
    func terminateAll() async {
        let processes = running.all()
        let grace = configuration.terminateGrace
        await withTaskGroup(of: Void.self) { group in
            for process in processes { group.addTask { await process.terminate(grace: grace) } }
        }
    }

    /// Waits until every session has finished its end: the agent gone, the changes applied, the working copy removed.
    /// The wait is long on purpose (the last write-back of a big copy takes a while; a process that is stopped in the
    /// middle of it loses the work of the agent) but not endless; a supervisor that kills sooner needs a longer grace
    /// period of its own (docs/13).
    func drain() async {
        let deadline = Date().addingTimeInterval(configuration.terminateGrace + 120)
        while running.sessions > 0 && Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }

    var activeSessions: Int { running.sessions }
}

/// The agents that run now and how many sessions are open.
private final class ACPRunning: @unchecked Sendable {
    private let lock = NSLock()
    private var processes: [UUID: AgentProcess] = [:]
    private var open = 0

    var sessions: Int { lock.withLock { open } }

    func began() { lock.withLock { open += 1 } }
    func ended() { lock.withLock { open -= 1 } }

    func add(_ process: AgentProcess) -> UUID {
        let id = UUID()
        lock.withLock { processes[id] = process }
        return id
    }

    func remove(_ id: UUID) { lock.withLock { processes[id] = nil } }
    func all() -> [AgentProcess] { lock.withLock { Array(processes.values) } }
}

/// What a client sends first (`configure`): the access the person chose (docs/08, "Zápis mimo Note62") and the folders
/// the client does not send as context.
struct ACPConfigure: Equatable {
    /// `full`: the server answers the permission requests of the agent itself. `ask`: they go to the client unchanged.
    enum Access: String { case full, ask }

    var access: Access
    var excludedFolders: [String]
    /// The events the client asked the server to send (`events` of `configure`); a client that does not know an event
    /// never gets it.
    var events: Set<String> = []

    /// The event that tells the client a write of the agent ended in a conflict (docs/13).
    static let conflictEvent = "conflict"
    var wantsConflictEvents: Bool { events.contains(Self.conflictEvent) }

    /// The most folders a client may exclude, and the longest path of one.
    static let maxFolders = 1000
    static let maxPathBytes = 1024
    static let maxEvents = 32

    /// Nil when the message is not a well-formed `configure`.
    init?(_ text: String) {
        guard let message = JSONValue.parse(Data(text.utf8))?.objectValue, message["event"]?.stringValue == "configure",
            let access = message["access"]?.stringValue.flatMap(Access.init(rawValue:))
        else { return nil }
        var folders: [String] = []
        if let value = message["excludedFolders"] {
            guard let items = value.arrayValue, items.count <= Self.maxFolders else { return nil }
            for item in items {
                guard let path = item.stringValue, path.utf8.count <= Self.maxPathBytes,
                    let clean = try? NoteAccess.validatedExclusion(path)
                else { return nil }
                folders.append(clean)
            }
        }
        self.access = access
        excludedFolders = folders
        // Unknown names are ignored (a newer client); the list is bounded like the other lists.
        if let value = message["events"] {
            guard let items = value.arrayValue, items.count <= Self.maxEvents else { return nil }
            events = Set(items.compactMap(\.stringValue))
        }
    }
}
