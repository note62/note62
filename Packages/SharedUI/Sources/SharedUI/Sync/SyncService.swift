import Foundation
import Observation
import SyncKit
import VaultKit

/// When the service runs (`docs/06-sync.md`, "Kdy se synchronizuje"). Tests use short durations.
public struct SyncSchedule: Sendable, Equatable {
    /// The pause after the last change in the vault until a run starts.
    public var debounce: Duration
    /// A run starts at the latest this long after the first change that has not been synchronized yet, even when
    /// the changes keep coming (typing in a note saves every second or so).
    public var maxDebounce: Duration
    /// The pause between runs when nothing happens.
    public var interval: Duration
    /// The first pause after a failure; it doubles with every failure in a row up to ``backoffMax``.
    public var backoffBase: Duration
    public var backoffMax: Duration
    /// The pause between a notification of the server ("something changed") and the run it starts: what the server
    /// changes in a burst is fetched by one run.
    public var notifyDelay: Duration

    public init(
        debounce: Duration = .seconds(3), maxDebounce: Duration = .seconds(30), interval: Duration = .seconds(300),
        backoffBase: Duration = .seconds(30), backoffMax: Duration = .seconds(900),
        notifyDelay: Duration = .milliseconds(500)
    ) {
        self.notifyDelay = notifyDelay
        self.debounce = debounce
        self.maxDebounce = maxDebounce
        self.interval = interval
        self.backoffBase = backoffBase
        self.backoffMax = backoffMax
    }

    /// The pause after `failures` failures in a row (at least one).
    func backoff(afterFailures failures: Int) -> Duration {
        let steps = min(max(failures, 1) - 1, 20)
        return min(backoffBase * (1 << steps), backoffMax)
    }
}

/// What the top bar shows.
public enum SyncIndicator: Equatable, Sendable {
    case off
    case synced
    case syncing
    case error
    case conflicts
}

/// The synchronization of the open vault: one ``SyncEngine`` behind a view model that decides when to run (at
/// the start, after changes in the vault with a pause, periodically, on request), backs off after a failure and
/// tells the UI what is going on.
///
/// Invariants (every change of this class has to keep them):
/// 1. The engine runs only while the service is started, the synchronization is on, nobody is replacing the account
///    or the secrets (`reconfiguring`) and the secrets are known to belong to the account.
/// 2. At most one run per vault works on the state and the files at a time, also across stopped services and
///    restarts (`lastRuns`).
/// 3. A run belongs to one `generation`; stopping and every change of the account or the secrets start a new one.
///    What a run of an older generation produces (a result, a freshly built engine) is dropped.
/// 4. The account in `account.json` and the secrets in the Keychain change together or not at all (a failed save
///    puts the old secrets back); the changes are serialized, so two of them never interleave.
/// 5. The service of a vault is shared by its windows and owned by none of them; it runs from the first attach to
///    the last detach, and a session attaches at most once and only while it is alive.
/// 6. The synchronization state belongs to the server and the principal (user, access key), never to the vault alone.
///
/// The service never touches the editor. A file the engine replaces is written to the vault like any other write
/// from outside, so the watcher of the ``VaultSession`` reports it and the open note takes it through the usual
/// handling of changes on disk (``OpenNote/diskDidChange(_:)``): a note without unsaved changes shows the new text,
/// one with unsaved changes gets the conflict dialog and keeps what was typed.
@MainActor
@Observable
public final class SyncService {
    public let vault: Vault
    public private(set) var account: SyncAccount
    /// A run is in progress.
    public private(set) var isRunning = false
    /// When the last run that finished without a failure ended.
    public private(set) var lastRun: Date?
    /// What the last run that changed something did (later runs that found nothing keep it).
    public private(set) var lastReport: SyncReport?
    /// Why the last run failed; cleared by a run that works.
    public private(set) var failure: SyncFailure?
    /// Files the last run could not transfer (the run itself went through): the notes in them are not synchronized.
    public private(set) var failedFiles: [SyncReport.Failure] = []
    /// When the next run starts by itself (after a failure: when the retry comes), `nil` when none is planned.
    public private(set) var nextRun: Date?
    /// How many conflicts wait for the user (``SyncEngine/conflicts(includeResolved:)``).
    public internal(set) var openConflicts = 0
    /// How many failures in a row (the exponent of the pause).
    public private(set) var consecutiveFailures = 0
    /// How many runs started (tests).
    public private(set) var runCount = 0

    @ObservationIgnored private let accounts: any SyncAccountStore
    @ObservationIgnored private let credentials: any SyncCredentialStore
    @ObservationIgnored private let backend: any SyncBackend
    @ObservationIgnored private let schedule: SyncSchedule
    @ObservationIgnored private let clock: @Sendable () -> Date
    @ObservationIgnored var engine: SyncEngine?
    @ObservationIgnored private var engineAllowsMassDeletion = false
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    /// Listens to the notifications of the server and starts a run when it says something changed.
    @ObservationIgnored private var notifierTask: Task<Void, Never>?
    /// Changes the service was told about while a run was going on: another run follows it.
    @ObservationIgnored private var rerunRequested = false
    /// When the first change that no run has taken yet arrived (for ``SyncSchedule/maxDebounce``).
    @ObservationIgnored private var firstPendingChange: ContinuousClock.Instant?
    /// Grows whenever the service stops or the account changes; a run of an older generation drops its result.
    @ObservationIgnored var generation = 0
    @ObservationIgnored var started = false
    /// How many sessions of the vault (windows) use the service: it stops with the last one.
    @ObservationIgnored private var attachments = 0
    /// Greater than zero while the account or the secrets are being replaced: no run starts meanwhile.
    @ObservationIgnored var reconfiguring = 0
    /// A failed save could not put the old secrets back: they may not belong to the account, so nothing runs until
    /// the next save that writes secrets.
    @ObservationIgnored var secretsUntrusted = false
    /// The changes of the account and the secrets run one after another (``exclusive(_:)``).
    @ObservationIgnored private var changing = false
    @ObservationIgnored private var changeWaiters: [CheckedContinuation<Void, Never>] = []
    /// The actions of the conflict window, serialized with the runs (`SyncService+Conflicts.swift`).
    @ObservationIgnored var conflictQueue = ConflictQueue()
    /// The latest run of each vault, also of a service that was stopped: a cancelled run ends only when the
    /// engine notices it, and a new run of the same vault (a restart, a changed account, the vault opened again)
    /// must not work on the same state and the same files at the same time.
    static var lastRuns: [UUID: Task<Void, Never>] = [:]
    /// The services alive now, one per vault: all windows of a vault share its synchronization.
    private static var shared: [UUID: WeakService] = [:]

    private final class WeakService {
        weak var service: SyncService?
        init(_ service: SyncService) { self.service = service }
    }

    public init(
        vault: Vault, accounts: any SyncAccountStore, credentials: any SyncCredentialStore,
        backend: any SyncBackend, schedule: SyncSchedule = SyncSchedule(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.vault = vault
        self.accounts = accounts
        self.credentials = credentials
        self.backend = backend
        self.schedule = schedule
        self.clock = clock
        account = accounts.load(vault: vault.id) ?? SyncAccount()
    }

    /// The service of a vault with what the app provides for all vaults.
    public convenience init(vault: Vault, services: SyncServices) {
        self.init(
            vault: vault, accounts: services.accounts, credentials: services.credentials, backend: services.backend,
            schedule: services.schedule)
    }

    /// The service of `vault` that all its windows share: the same vault open in two windows must not run two
    /// engines, and turning the synchronization off in one window has to stop it in the other.
    public static func shared(vault: Vault, services: SyncServices) -> SyncService {
        if let existing = shared[vault.id]?.service { return existing }
        let created = SyncService(vault: vault, services: services)
        shared[vault.id] = WeakService(created)
        shared = shared.filter { $0.value.service != nil }
        return created
    }

    /// A session of the vault begins to use the service; it starts with the first one.
    public func attach() {
        attachments += 1
        start()
    }

    /// A session of the vault is done with the service; it stops with the last one.
    public func detach() {
        attachments = max(0, attachments - 1)
        if attachments == 0 { stop() }
    }

    // MARK: State for the UI

    public var isEnabled: Bool { account.isEnabled }

    public var indicator: SyncIndicator {
        if !account.isEnabled { return .off }
        if isRunning { return .syncing }
        if failure != nil || !failedFiles.isEmpty { return .error }
        if openConflicts > 0 { return .conflicts }
        // Before the first run ends the service is about to run (the start), which is "in progress" too.
        return lastRun == nil ? .syncing : .synced
    }

    // MARK: Life cycle

    /// Starts the service with the vault (the session has started its watcher): a run follows at once when the
    /// synchronization is on.
    public func start() {
        guard !started else { return }
        started = true
        if account.isEnabled { startRun() }
        startNotifier()
    }

    /// Stops everything: a run in progress is cancelled (it leaves the state consistent, the next one continues),
    /// no run is planned. The service can be started again.
    public func stop() {
        started = false
        generation += 1
        timer?.cancel()
        timer = nil
        runTask?.cancel()
        runTask = nil
        notifierTask?.cancel()
        notifierTask = nil
        engine = nil
        isRunning = false
        rerunRequested = false
        firstPendingChange = nil
        nextRun = nil
    }

    // MARK: Triggers

    /// The watcher of the vault reported changes: a run follows after the pause. Changes of the app's own files in
    /// `.note62/` and of the trash do not count (they are not synchronized).
    public func vaultDidChange(_ batch: [VaultChange]) {
        guard started, account.isEnabled, batch.contains(where: Self.isSynchronized) else { return }
        if isRunning {
            rerunRequested = true
            return
        }
        // While the server fails, the retry with its growing pause takes the changes too: no extra requests.
        guard failure == nil else { return }
        let now = ContinuousClock.now
        let first = firstPendingChange ?? now
        firstPendingChange = first
        let waited = now - first
        arm(after: max(.zero, min(schedule.debounce, schedule.maxDebounce - waited)))
    }

    /// The app came back to the foreground: a run follows after the pause (unless one is going or backing off).
    public func appDidBecomeActive() {
        guard started, account.isEnabled, !isRunning, failure == nil else { return }
        arm(after: schedule.debounce)
    }

    /// "Synchronize now": runs at once, also when the service backs off. Returns when the run has ended.
    /// - Parameter allowMassDeletion: the user confirmed a deletion that looked like a failure.
    public func syncNow(allowMassDeletion: Bool = false) async {
        guard started, account.isEnabled else { return }
        if isRunning {
            await runTask?.value
            // The run that was going did not have the confirmation: it has to run once more with it.
            guard allowMassDeletion, started, account.isEnabled, !isRunning else { return }
        }
        startRun(allowMassDeletion: allowMassDeletion)
        await runTask?.value
    }

    /// The server says something changed (or the connection to it is back after an outage): a run follows after a
    /// short pause, also while the service backs off after a failure that can pass by itself (the server is
    /// reachable, or the retry would only come later). A notification carries no data: the run finds out what
    /// changed the usual way.
    func remoteDidChange() {
        guard started, account.isEnabled, failure?.retriesAutomatically ?? true else { return }
        if isRunning {
            rerunRequested = true
            return
        }
        arm(after: schedule.notifyDelay)
    }

    /// Opens the connection for the notifications of the server (when it offers them) for as long as this account
    /// lives. A new account or new secrets start it again.
    private func startNotifier() {
        notifierTask?.cancel()
        notifierTask = nil
        guard started, account.isEnabled, account.isTested, reconfiguring == 0 else { return }
        let current = generation
        let account = account
        let vault = vault
        let backend = backend
        notifierTask = Task { [weak self] in
            guard let notifier = try? await backend.makeNotifier(account: account, vault: vault),
                !Task.isCancelled
            else { return }
            for await _ in notifier.events() {
                guard let self, current == self.generation, !Task.isCancelled else { return }
                self.remoteDidChange()
            }
        }
    }

    private static func isSynchronized(_ change: VaultChange) -> Bool {
        switch change {
        case .rescan: return true
        case .changed(let path), .subtreeChanged(let path):
            return !(path == ".note62" || path.hasPrefix(".note62/") || path == ".trash" || path.hasPrefix(".trash/"))
        }
    }

    // MARK: Scheduling

    private func arm(after delay: Duration) {
        timer?.cancel()
        nextRun = clock().addingTimeInterval(delay.seconds)
        timer = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.timer = nil
            self.startRun()
        }
    }

    func startRun(allowMassDeletion: Bool = false) {
        if conflictQueue.actions > 0, started, account.isEnabled, !isRunning {
            // What was asked for waits, with the confirmation of the user if there was one.
            conflictQueue.runDeferred = true
            conflictQueue.deferredMassDeletion = conflictQueue.deferredMassDeletion || allowMassDeletion
            return
        }
        guard started, account.isEnabled, !isRunning, reconfiguring == 0, !secretsUntrusted else { return }
        timer?.cancel()
        timer = nil
        nextRun = nil
        isRunning = true
        rerunRequested = false
        firstPendingChange = nil
        runCount += 1
        let current = generation
        let previous = Self.lastRuns[vault.id]
        let task = Task { [weak self] in
            // A run that was cancelled may still be going: wait until it has let go of the state.
            await previous?.value
            guard !Task.isCancelled else { return }
            await self?.perform(generation: current, allowMassDeletion: allowMassDeletion)
        }
        Self.lastRuns[vault.id] = task
        runTask = task
    }

    private func perform(generation current: Int, allowMassDeletion: Bool) async {
        var outcome: Result<SyncReport, any Error>
        var conflicts: Int?
        // Stopped or reconfigured while it waited for the run before: nothing to do, and no engine to build.
        guard current == generation, !Task.isCancelled else { return }
        do {
            let engine = try await engine(allowMassDeletion: allowMassDeletion, generation: current)
            outcome = .success(try await engine.sync())
            conflicts = await openConflictCount(of: engine)
        } catch {
            outcome = .failure(error)
        }
        // The service was stopped or reconfigured meanwhile: the outcome belongs to something that is gone.
        guard current == generation, !Task.isCancelled else { return }
        isRunning = false
        runTask = nil
        if let conflicts { openConflicts = conflicts }
        switch outcome {
        case .success(let report):
            // A run that found nothing to do keeps the summary of the last one that did something.
            // A run with files that failed is never hidden by a later one that found nothing: the user must see it.
            if !report.madeNoChanges || !report.failed.isEmpty || lastReport == nil { lastReport = report }
            failedFiles = report.failed
            lastRun = clock()
            failure = nil
            consecutiveFailures = 0
            arm(after: rerunRequested ? schedule.debounce : schedule.interval)
        case .failure(let error):
            let failed = SyncFailure(error)
            failure = failed
            consecutiveFailures += 1
            // The next run must not reuse an engine that may have been built from a state that failed.
            if failed.kind == .notConfigured { engine = nil }
            if failed.retriesAutomatically {
                arm(after: schedule.backoff(afterFailures: consecutiveFailures))
            } else {
                nextRun = nil
            }
        }
        rerunRequested = false
    }

    /// The conflicts that still wait for the user. The popover tells the user to delete the version they do not
    /// need; a conflict of which either file is gone was resolved by hand, so it is closed here (both files stay as
    /// they are, nothing is moved), or the pill would show it for ever.
    private func openConflictCount(of engine: SyncEngine) async -> Int? {
        guard let open = try? await engine.conflicts() else { return nil }
        let root = vault.rootURL
        var remaining = open.count
        for conflict in open {
            let both = [conflict.path, conflict.copyPath].allSatisfy {
                FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path)
            }
            if !both, (try? await engine.resolve(conflict.id, with: .keepBoth)) != nil { remaining -= 1 }
        }
        return remaining
    }

    func engine(allowMassDeletion: Bool, generation current: Int) async throws -> SyncEngine {
        if let engine, engineAllowsMassDeletion == allowMassDeletion { return engine }
        let account = account
        let secret: SyncSecret?
        do { secret = try await credentials.secret(for: vault.id) } catch { throw Self.keychain(error) }
        // Secrets of another kind than the account (WebDAV secrets for an S3 account) are no secrets for it.
        guard let secret, secret.kind == account.kind else { throw SyncSetupError.missingCredentials }
        let built = try await backend.makeEngine(
            account: account, vault: vault, principal: secret.identity, allowMassDeletion: allowMassDeletion)
        // The account or the secrets changed while the engine was being built: it belongs to the old ones and must
        // not be kept for the next run.
        guard current == generation else { throw CancellationError() }
        engine = built
        engineAllowsMassDeletion = allowMassDeletion
        return built
    }

    // MARK: Account

    /// Tests the connection of `draft` with the capability probe (it needs about 15 requests and a second or two).
    /// Nothing is stored. Without `secret` the one in the Keychain is used.
    public func testConnection(
        _ draft: SyncAccount, secret: SyncSecret?, headerValues: [String: String] = [:]
    ) async throws -> SyncAccount {
        let used: SyncSecret
        if let secret {
            used = secret
        } else {
            do {
                guard let stored = try await credentials.secret(for: vault.id) else {
                    throw SyncSetupError.missingCredentials
                }
                used = stored
            } catch let error as SyncSetupError {
                throw error
            } catch {
                throw Self.keychain(error)
            }
        }
        let stored: [String: String]
        do { stored = try await credentials.headerValues(for: vault.id) } catch { throw Self.keychain(error) }
        let headers = try Self.effectiveHeaders(of: draft, typed: headerValues, stored: stored)
        return try await backend.probe(draft, secret: used, headers: headers)
    }

    /// The values of the headers of `account`: what was typed, else what is stored. A name without a value, a name
    /// that is not allowed and a value that is not valid are errors (the names only, never a value).
    static func effectiveHeaders(
        of account: SyncAccount, typed: [String: String], stored: [String: String]
    ) throws -> [String: String] {
        do { try CustomHeaders.validate(names: account.customHeaderNames) } catch let problem as CustomHeaders.Problem {
            throw SyncSetupError.header(problem)
        }
        var result: [String: String] = [:]
        for name in account.customHeaderNames {
            let typedValue = typed[name].flatMap { $0.isEmpty ? nil : $0 }
            do { try CustomHeaders.validate(name: name, value: typedValue ?? stored[name] ?? "") } catch let problem
                as CustomHeaders.Problem
            {
                throw SyncSetupError.header(problem)
            }
            result[name] = typedValue ?? stored[name]
        }
        return result
    }

    /// What is in the Keychain for this vault: the kind of the account and the user name or access key ID (never
    /// the secret part).
    public func storedCredentials() async -> (kind: SyncAdapterKind, identity: String)? {
        switch try? await credentials.secret(for: vault.id) {
        case .webDAV(let user, _)?: (.webDAV, user)
        case .s3(let key, _)?: (.s3, key)
        case nil: nil
        }
    }

    /// Stores the account and, when given, the secrets. A changed connection drops the test result and turns the
    /// synchronization off: it has to be tested again before it runs. When the account cannot be written, the
    /// secrets that were replaced for it are put back.
    public func save(_ new: SyncAccount, secret: SyncSecret?, headerValues: [String: String] = [:]) async throws {
        try await exclusive {
            var updated = new
            // Without the result of a test of this connection the synchronization cannot run.
            if !updated.isTested { updated.isEnabled = false }
            // The run that is going works with the old server: it has to be over before the secrets change, or it
            // could send the new password there.
            await quiesce()
            defer { resume() }
            let previous: SyncSecret?
            do { previous = try await credentials.secret(for: vault.id) } catch { throw Self.keychain(error) }
            let previousHeaders: [String: String]
            do { previousHeaders = try await credentials.headerValues(for: vault.id) } catch {
                throw Self.keychain(error)
            }
            let headers = try Self.effectiveHeaders(of: updated, typed: headerValues, stored: previousHeaders)
            if updated.isEnabled {
                guard let effective = secret ?? previous, effective.kind == updated.kind else {
                    throw SyncSetupError.missingCredentials
                }
            }
            if let secret {
                do { try await credentials.setSecret(secret, for: vault.id) } catch { throw Self.keychain(error) }
            }
            if headers != previousHeaders {
                do { try await credentials.setHeaderValues(headers, for: vault.id) } catch {
                    if secret != nil { await restore(previous) }
                    throw Self.keychain(error)
                }
            }
            do {
                try accounts.save(updated, vault: vault.id)
            } catch {
                if secret != nil { await restore(previous) }
                if headers != previousHeaders { await restoreHeaders(previousHeaders) }
                throw error
            }
            if secret != nil { secretsUntrusted = false }
            account = updated
            // What the popover would show belongs to the old connection.
            clearState()
        }
    }

    /// Puts the secrets back after a failed save; when the Keychain refuses that too, nothing runs until the next
    /// save, because the account and the secrets would not match.
    private func restore(_ previous: SyncSecret?) async {
        do {
            if let previous {
                try await credentials.setSecret(previous, for: vault.id)
            } else {
                try await credentials.removeSecret(for: vault.id)
            }
        } catch {
            secretsUntrusted = true
            failure = SyncFailure(kind: .other, detail: "secrets")
        }
    }

    private func restoreHeaders(_ previous: [String: String]) async {
        do {
            try await credentials.setHeaderValues(previous, for: vault.id)
        } catch {
            secretsUntrusted = true
            failure = SyncFailure(kind: .other, detail: "secrets")
        }
    }

    /// Turns the synchronization of this vault on or off. Turning it on needs a tested connection and secrets.
    public func setEnabled(_ on: Bool) async throws {
        try await exclusive {
            guard on != account.isEnabled else { return }
            if on {
                guard account.isTested else { throw SyncSetupError.notTested }
                let stored: SyncSecret?
                do { stored = try await credentials.secret(for: vault.id) } catch { throw Self.keychain(error) }
                guard let stored, stored.kind == account.kind else { throw SyncSetupError.missingCredentials }
            }
            await quiesce()
            defer { resume() }
            try applyEnabled(on)
        }
    }

    /// Forgets the secrets of this vault in the Keychain and turns the synchronization off.
    public func removeCredentials() async throws {
        try await exclusive {
            await quiesce()
            defer { resume() }
            if account.isEnabled { try applyEnabled(false) }
            do { try await credentials.removeSecret(for: vault.id) } catch { throw Self.keychain(error) }
            // The values of the extra headers are secrets as well, and a name without a value is of no use.
            do { try await credentials.setHeaderValues([:], for: vault.id) } catch { throw Self.keychain(error) }
            if !account.customHeaderNames.isEmpty {
                var updated = account
                updated.customHeaderNames = []
                updated.forgetProbe()
                try accounts.save(updated, vault: vault.id)
                account = updated
            }
        }
    }

    private func applyEnabled(_ on: Bool) throws {
        var updated = account
        updated.isEnabled = on
        try accounts.save(updated, vault: vault.id)
        account = updated
        if !on { clearState() }
    }

    /// Runs `work` when no other change of the account or the secrets is going on: two of them interleaving at
    /// their awaits could leave the account of one with the secrets of the other.
    private func exclusive<T>(_ work: () async throws -> T) async throws -> T {
        if changing {
            await withCheckedContinuation { changeWaiters.append($0) }
        } else {
            changing = true
        }
        defer {
            if changeWaiters.isEmpty {
                changing = false
            } else {
                changeWaiters.removeFirst().resume()
            }
        }
        return try await work()
    }

    /// Stops the run in progress and waits until it has really ended. No run starts until ``resume()``.
    private func quiesce() async {
        reconfiguring += 1
        resetAfterAccountChange()
        await Self.lastRuns[vault.id]?.value
        await waitForConflictActions()
    }

    /// The account and the secrets are settled: the run that belongs to them starts (when it is on).
    private func resume() {
        reconfiguring -= 1
        if started {
            startRun()
            startNotifier()
        }
    }

    private func resetAfterAccountChange() {
        generation += 1
        timer?.cancel()
        timer = nil
        runTask?.cancel()
        runTask = nil
        notifierTask?.cancel()
        notifierTask = nil
        engine = nil
        isRunning = false
        rerunRequested = false
        firstPendingChange = nil
        nextRun = nil
    }

    /// Off: what the popover would show about the last runs is no longer true.
    private func clearState() {
        failure = nil
        failedFiles = []
        consecutiveFailures = 0
        openConflicts = 0
        lastRun = nil
        lastReport = nil
    }

    private static func keychain(_ error: any Error) -> SyncSetupError {
        (error as? SyncSetupError) ?? .keychain((error as NSError).localizedDescription)
    }
}

extension Duration {
    fileprivate var seconds: TimeInterval {
        let parts = components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}

/// What the app lends to the synchronization of every vault: where the accounts and the secrets live, what builds
/// the engine and when it runs. Tests and debug runs use the in-memory kinds.
public struct SyncServices: Sendable {
    public var accounts: any SyncAccountStore
    public var credentials: any SyncCredentialStore
    public var backend: any SyncBackend
    public var schedule: SyncSchedule

    public init(
        accounts: any SyncAccountStore, credentials: any SyncCredentialStore, backend: any SyncBackend,
        schedule: SyncSchedule = SyncSchedule()
    ) {
        self.accounts = accounts
        self.credentials = credentials
        self.backend = backend
        self.schedule = schedule
    }

    #if canImport(Security)
    /// The app: accounts in `Application Support`, secrets in the Keychain, WebDAV and S3 over the network.
    public static func live(
        applicationSupport: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0],
        credentials: any SyncCredentialStore = KeychainSyncCredentialStore()
    ) -> SyncServices {
        SyncServices(
            accounts: FileSyncAccountStore(applicationSupport: applicationSupport), credentials: credentials,
            backend: LiveSyncBackend(
                credentials: credentials, applicationSupport: applicationSupport, deviceName: deviceName()))
    }
    #endif

    /// The name of this device in the names of conflict copies and in the history.
    public static func deviceName() -> String {
        #if os(macOS)
        if let name = Host.current().localizedName, !name.isEmpty { return name }
        #endif
        let host = ProcessInfo.processInfo.hostName
        return host.split(separator: ".").first.map(String.init) ?? "Note62"
    }
}
