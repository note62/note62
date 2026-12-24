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
    /// How old the result of the capability probe of a WebDAV account may get before it is measured again: a server
    /// is upgraded (it learns the extensions of `note62d`, or a proxy in front of it changes) while the account
    /// stays as it was tested.
    public var reprobeAfter: Duration

    public init(
        debounce: Duration = .seconds(3), maxDebounce: Duration = .seconds(30), interval: Duration = .seconds(300),
        backoffBase: Duration = .seconds(30), backoffMax: Duration = .seconds(900),
        notifyDelay: Duration = .milliseconds(500), reprobeAfter: Duration = .seconds(7 * 24 * 3600)
    ) {
        self.notifyDelay = notifyDelay
        self.reprobeAfter = reprobeAfter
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
    /// The run went through, but some files were left alone on purpose (names that differ only in letter case),
    /// so the vault is not fully synchronized.
    case incomplete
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
    /// The vault the service works on. A stopped service takes the newly opened one (``shared(vault:services:)``),
    /// whose ignore rules and root are current.
    public private(set) var vault: Vault
    public internal(set) var account: SyncAccount
    /// A run is in progress.
    public private(set) var isRunning = false
    /// When the last run that finished without a failure ended.
    public private(set) var lastRun: Date?
    /// What the last run that changed something did (later runs that found nothing keep it).
    public private(set) var lastReport: SyncReport?
    /// Why the last run failed; cleared by a run that works.
    public internal(set) var failure: SyncFailure?
    /// Files the last run could not transfer (the run itself went through): the notes in them are not synchronized.
    public private(set) var failedFiles: [SyncReport.Failure] = []
    /// Groups of paths that differ only in letter case, as the last run saw them: they are left alone (neither
    /// uploaded, downloaded nor deleted) until the user renames one of them, so they are not synchronized.
    public private(set) var collisions: [[String]] = []
    /// Names on the server that the listings left out (not in NFC, colliding, not ours, not opening): they are not
    /// synchronized. See ``listingIssueGroups``.
    public internal(set) var listingIssues: [ListingIssue] = []
    /// When the next run starts by itself (after a failure: when the retry comes), `nil` when none is planned.
    public private(set) var nextRun: Date?
    /// How many conflicts wait for the user (``SyncEngine/conflicts(includeResolved:)``).
    public internal(set) var openConflicts = 0
    /// How many failures in a row (the exponent of the pause).
    public private(set) var consecutiveFailures = 0
    /// How many runs started (tests).
    public private(set) var runCount = 0
    /// The number (`runCount` when it started) of the last run that ended with a result for the current account.
    public private(set) var lastCompletedRun = 0
    /// Tells who listens how each successful run ended (the panel of a remote agent learns what the server changed).
    public nonisolated let reports = SyncReportFeed()
    /// Where a running conversion to a new place is (`SyncConversion.swift`); `nil` when none is going on.
    public internal(set) var conversion: SyncConversionProgress?
    @ObservationIgnored var conversionTask: Task<ConversionResult, any Error>?
    /// The number of the latest progress report taken (the reports hop to the main actor and may arrive out of order).
    @ObservationIgnored var conversionSequence = 0
    @ObservationIgnored var conversionRunID = 0
    /// How far the first download of a connected vault is (`FirstDownload.swift`); `nil` when none is going on.
    public internal(set) var initialDownloadProgress: DownloadProgress?
    /// Files the last run left for later (they change on the server, or wait for a lock): this Mac may hold an older
    /// version of them, so it is not a complete copy yet.
    public internal(set) var deferredFiles: [String] = []
    /// Lock metadata files (state, keys, journal) the last run could not transfer: the notes sync without them, but
    /// this Mac may hold stale or missing lock state.
    public internal(set) var lockMetadataFailures: [String] = []
    /// Files the last run left out because they are over the size limit, on this Mac or only on the server.
    public internal(set) var skippedFiles: [String] = []
    /// Files the last run did not synchronize as they are not on this device (``SyncReport/notDownloaded``).
    public internal(set) var notDownloadedFiles: [String] = []
    /// A conversion that was going on when the app ended: something may be left at its new place (`SyncConversion.swift`).
    public internal(set) var interruptedConversion: InterruptedConversion?
    /// The first run found notes on both sides and waits for the user's choice (``decideFirstSync(_:)``).
    public internal(set) var firstSyncQuestion: FirstSyncQuestion?
    /// What the first run does: the user's choice (until a run goes through), else what the app asks for.
    @ObservationIgnored var firstSync: (choice: FirstSyncMode?, fallback: FirstSyncMode)

    @ObservationIgnored let accounts: any SyncAccountStore
    @ObservationIgnored let credentials: any SyncCredentialStore
    @ObservationIgnored let backend: any SyncBackend
    /// Where this device keeps the key of an encrypted vault (the Keychain in the app).
    @ObservationIgnored let keys: any VaultKeyStore
    /// The cost of the password derivation and the bounds accepted from a header (tests make it cheap).
    @ObservationIgnored let encryption: VaultEncryptionConfiguration
    @ObservationIgnored let schedule: SyncSchedule
    @ObservationIgnored let clock: @Sendable () -> Date
    @ObservationIgnored var engine: SyncEngine?
    @ObservationIgnored private var engineAllowsMassDeletion = false
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored var runTask: Task<Void, Never>?
    /// The capability probe is being measured again (``refreshProbeIfStale()``).
    @ObservationIgnored var reprobing = false
    /// A new measurement came out worse than the stored protection once: it is believed when it does so again.
    @ObservationIgnored var reprobeDowngradeSeen = false
    /// The change token the last successful run ended with: what the server was at when that run looked at it.
    @ObservationIgnored var syncedCursor: String?
    /// Listens to the notifications of the server and starts a run when it says something changed.
    @ObservationIgnored var notifierTask: Task<Void, Never>?
    deinit { notifierTask?.cancel() }  // nobody is left to stop it, and it would stay connected
    /// Changes the service was told about while a run was going on: another run follows it.
    @ObservationIgnored var rerunRequested = false
    /// Changes that no successful run has taken yet (also while the service backs off); see ``sendPendingChanges()``.
    @ObservationIgnored private(set) var unsentChanges = false
    /// When the first change that no run has taken yet arrived (for ``SyncSchedule/maxDebounce``).
    @ObservationIgnored var firstPendingChange: ContinuousClock.Instant?
    /// Grows whenever the service stops or the account changes; a run of an older generation drops its result.
    @ObservationIgnored var generation = 0
    @ObservationIgnored var started = false
    /// How many sessions of the vault (windows) use the service: it stops with the last one.
    @ObservationIgnored var attachments = 0
    /// The ID the server has for the vault when it differs from the local one (#1008); see ``watchServerVaultID(owner:_:)``.
    @ObservationIgnored var sharedID = SharedIDWatch()
    /// Why the vault has not taken the ID its server has (#1026), for the popover; `nil` while nothing stands in the way.
    public internal(set) var vaultIDAdoptionIssue: VaultIDAdoptionIssue?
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

    /// The services alive now.
    static var sharedServices: [SyncService] { shared.values.compactMap(\.service) }

    private final class WeakService {
        weak var service: SyncService?
        init(_ service: SyncService) { self.service = service }
    }

    public init(
        vault: Vault, accounts: any SyncAccountStore, credentials: any SyncCredentialStore,
        backend: any SyncBackend, keys: any VaultKeyStore,
        encryption: VaultEncryptionConfiguration = .standard, firstSync: FirstSyncMode = .merge,
        schedule: SyncSchedule = SyncSchedule(), clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.vault = vault
        self.accounts = accounts
        self.credentials = credentials
        self.backend = backend
        self.keys = keys
        self.encryption = encryption
        self.schedule = schedule
        self.clock = clock
        self.firstSync = (nil, firstSync)
        account = accounts.load(vault: vault.id) ?? SyncAccount()
        interruptedConversion = backend.interruptedConversion(vault: vault.id)
    }

    /// The service of a vault with what the app provides for all vaults.
    public convenience init(vault: Vault, services: SyncServices) {
        self.init(
            vault: vault, accounts: services.accounts, credentials: services.credentials, backend: services.backend,
            keys: services.keys, encryption: services.encryption, firstSync: services.firstSync,
            schedule: services.schedule)
    }

    /// The service of `vault` that all its windows share: the same vault open in two windows must not run two
    /// engines, and turning the synchronization off in one window has to stop it in the other.
    public static func shared(vault: Vault, services: SyncServices) -> SyncService {
        if let existing = shared[vault.id]?.service {
            // Nobody uses it now: the vault was closed and opened again, maybe with other ignore rules. A service in
            // use keeps the vault its windows share.
            if existing.attachments == 0 { existing.vault = vault }
            return existing
        }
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
        if !collisions.isEmpty || listingIssueGroups.contains(where: \.affectsSynchronization) { return .incomplete }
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
        refreshProbeInBackground()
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
        syncedCursor = nil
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
        unsentChanges = true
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

    /// The editor stored a note. No run is planned here (the watcher does that); the change only counts as unsent.
    func noteWasWritten() {
        if account.isEnabled { unsentChanges = true }
    }

    /// The app came back to the foreground: a run follows after the pause (unless one is going or backing off).
    public func appDidBecomeActive() {
        refreshProbeInBackground()
        guard started, account.isEnabled, !isRunning, failure == nil else { return }
        arm(after: schedule.debounce)
    }

    /// "Synchronize now": runs at once, also when the service backs off. Returns when the run has ended.
    /// - Parameter allowMassDeletion: the user confirmed a deletion that looked like a failure.
    ///
    /// A run that it waits for and that is cancelled meanwhile (a change of the account or the secrets cancels the
    /// run and starts another one) does not count: it waits for the change and for the run that follows. It still
    /// returns without a run when none can start (the service is stopped or off, the secrets are not trusted, the
    /// conflict window defers the run, the account is being changed when it is called).
    public func syncNow(allowMassDeletion: Bool = false) async {
        let before = lastCompletedRun
        // A run that was going did not have the confirmation: one of its own has to follow.
        var confirmed = !allowMassDeletion
        var cancelled = false
        while !Task.isCancelled, started, account.isEnabled, !(confirmed && lastCompletedRun > before) {
            if isRunning {
                guard let task = runTask else { return }
                await task.value
                if lastCompletedRun == before { cancelled = true }
            } else if reconfiguring > 0 {
                guard cancelled else { return }
                // The change ends with `resume()`, which starts the run that belongs to the new account.
                _ = try? await exclusive {}
                cancelled = false
            } else {
                // Cancelled with no change of the account going on (the service was interrupted, a background
                // refresh expired): nothing replaces the run, and none is started for the caller.
                guard !cancelled else { return }
                startRun(allowMassDeletion: allowMassDeletion)
                guard isRunning, let task = runTask else { return }
                let number = runCount
                await task.value
                if lastCompletedRun >= number { confirmed = true } else { cancelled = true }
            }
        }
    }

    // MARK: Scheduling

    func arm(after delay: Duration) {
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
        unsentChanges = false
        firstPendingChange = nil
        runCount += 1
        let current = generation, number = runCount
        let previous = Self.lastRuns[vault.id]
        let task = Task { [weak self] in
            // A run that was cancelled may still be going: wait until it has let go of the state.
            await previous?.value
            guard !Task.isCancelled else { return }
            await self?.perform(generation: current, number: number, allowMassDeletion: allowMassDeletion)
        }
        Self.lastRuns[vault.id] = task
        runTask = task
    }

    private func perform(generation current: Int, number: Int, allowMassDeletion: Bool) async {
        var outcome: Result<SyncReport, any Error>
        var conflicts: Int?
        var cursor: String?
        var shared: SharedVaultID.Outcome?
        // Stopped or reconfigured while it waited for the run before: nothing to do, and no engine to build.
        guard current == generation, !Task.isCancelled else { return }
        do {
            let engine = try await engine(allowMassDeletion: allowMassDeletion, generation: current)
            // Both sides may hold notes after an interrupted download; the server is only read, so joining is safe.
            let mode = account.initialDownloadPending ? .merge : firstSync.choice ?? firstSync.fallback
            await engine.setFirstSyncMode(mode)
            outcome = .success(try await engine.sync())
            shared = await engine.sharedVaultID
            cursor = await engine.remoteToken
            conflicts = await openConflictCount(of: engine)
        } catch {
            outcome = .failure(error)
        }
        // The service was stopped or reconfigured meanwhile: the outcome belongs to something that is gone.
        guard current == generation, !Task.isCancelled else { return }
        isRunning = false
        runTask = nil
        lastCompletedRun = number
        if let conflicts { openConflicts = conflicts }
        switch outcome {
        case .success(let report):
            // A run that found nothing to do keeps the summary of the last one that did something.
            // A run with files that failed is never hidden by a later one that found nothing: the user must see it.
            if Self.shouldShow(report, replacing: lastReport) { lastReport = report }
            failedFiles = report.failed
            deferredFiles = report.deferred + report.lockDeferred
            lockMetadataFailures = report.lockJournalFailures.map(\.path)
            skippedFiles = report.skipped
            notDownloadedFiles = report.notDownloaded
            collisions = report.collisions
            listingIssues = report.listingIssues
            lastRun = clock()
            syncedCursor = cursor
            reports.publish(report)
            failure = nil
            forgetFirstSync()
            consecutiveFailures = 0
            // What was changed here during the first download is sent right after it.
            let completed = finishInitialDownload(after: report)
            arm(after: rerunRequested || completed ? schedule.debounce : schedule.interval)
            noteServerVaultID(shared, failure: report.sharedVaultIDFailure)
        case .failure(let error):
            let failed = SyncFailure(error)
            firstSyncQuestion = FirstSyncQuestion(error)
            failure = failed
            unsentChanges = true
            consecutiveFailures += 1
            // The next run must not reuse an engine that may have been built from a state that failed.
            // A vault that was set up again on the server (or a key that no longer fits) is not found by the old engine
            // either: the password brings a new one.
            let needsNewEngine: [SyncFailure.Kind] = [
                .notConfigured, .passwordRequired, .encryption, .serverNotEncrypted,
            ]
            if needsNewEngine.contains(failed.kind) { engine = nil }
            if failed.retriesAutomatically {
                arm(after: schedule.backoff(afterFailures: consecutiveFailures))
            } else {
                nextRun = nil
            }
        }
        rerunRequested = false
    }

    func engine(allowMassDeletion: Bool, generation current: Int) async throws -> SyncEngine {
        if let engine, engineAllowsMassDeletion == allowMassDeletion { return engine }
        let account = account
        let secret: SyncSecret?
        do { secret = try await credentials.secret(for: vault.id) } catch { throw Self.keychain(error) }
        // Secrets of another kind than the account (WebDAV secrets for an S3 account) are no secrets for it.
        guard let secret, secret.kind == account.kind else { throw SyncSetupError.missingCredentials }
        let built = try await backend.makeEngine(
            account: account, vault: vault, principal: secret.identity, allowMassDeletion: allowMassDeletion,
            preparation: AdapterPreparation(
                account: account, vault: vault.id, keys: keys,
                download: account.initialDownloadPending
                    ? .init(exists: downloadedCheck(), report: downloadProgressSink()) : nil))
        // The account or the secrets changed while the engine was being built: it belongs to the old ones and must
        // not be kept for the next run.
        guard current == generation else { throw CancellationError() }
        engine = built
        engineAllowsMassDeletion = allowMassDeletion
        return built
    }

    func applyEnabled(_ on: Bool) throws {
        var updated = account
        updated.isEnabled = on
        try accounts.save(updated, vault: vault.id)
        account = updated
        if !on { clearState() }
    }

    /// Runs `work` when no other change of the account or the secrets is going on: two of them interleaving at
    /// their awaits could leave the account of one with the secrets of the other.
    func exclusive<T>(_ work: () async throws -> T) async throws -> T {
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

    /// Stops the run in progress and the notifier and waits until both have really ended: until then something may
    /// still read the credentials or talk to the server of the old account. No run starts until ``resume()``.
    func quiesce() async {
        reconfiguring += 1
        let listening = notifierTask
        resetAfterAccountChange()
        await Self.lastRuns[vault.id]?.value
        await listening?.value
        await waitForConflictActions()
    }

    /// The account and the secrets are settled: the run that belongs to them starts (when it is on).
    func resume() {
        reconfiguring -= 1
        if started {
            startRun()
            startNotifier()
        }
    }

    private func resetAfterAccountChange() {
        generation += 1
        forgetFirstSync()
        timer?.cancel()
        timer = nil
        runTask?.cancel()
        runTask = nil
        notifierTask?.cancel()
        notifierTask = nil
        engine = nil
        syncedCursor = nil
        isRunning = false
        rerunRequested = false
        firstPendingChange = nil
        nextRun = nil
    }

    /// The time of a background refresh is up: the run in progress is cancelled although other sessions of the vault
    /// (a scene that stays alive in the background) keep the service attached, which ``detach()`` alone would not
    /// stop. The service stays started, so a run in the foreground can follow: it waits for the cancelled run to let
    /// go of the state (`lastRuns`) like after any other cancellation, and starts with a new engine.
    ///
    /// Returns at once; the cancelled run ends by itself. Nothing is planned (but the retry after a failure): the next run comes with the return to
    /// the foreground (``appDidBecomeActive()``), a change in the vault or "Sync Now".
    public func interruptRun() {
        guard started, isRunning else { return }
        // What the cancelled run produces (a result, a freshly built engine) belongs to a generation that is gone.
        generation += 1
        timer?.cancel()
        timer = nil
        runTask?.cancel()
        runTask = nil
        engine = nil
        syncedCursor = nil
        isRunning = false
        rerunRequested = false
        // What the run was to send may not have arrived.
        unsentChanges = true
        firstPendingChange = nil
        nextRun = nil
        // The notifier ignores the events of an older generation: it listens again.
        startNotifier()
        // A failure that retries by itself keeps its retry: foreground activation and changes in the vault plan nothing
        // while `failure` is set, so without the timer the synchronization would stand until someone steps in.
        if failure?.retriesAutomatically == true {
            arm(after: schedule.backoff(afterFailures: consecutiveFailures))
        }
    }

    /// Off: what the popover would show about the last runs is no longer true.
    func clearState() {
        failure = nil
        failedFiles = []
        initialDownloadProgress = nil
        deferredFiles = []
        lockMetadataFailures = []
        (skippedFiles, notDownloadedFiles) = ([], [])
        collisions = []
        listingIssues = []
        consecutiveFailures = 0
        openConflicts = 0
        lastRun = nil
        lastReport = nil
        forgetFirstSync()
    }
}
