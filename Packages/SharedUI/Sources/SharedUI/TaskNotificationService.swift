import Foundation
import IndexKit
import Observation
import TasksKit
import VaultKit

#if canImport(AppKit)
import AppKit
#endif

/// Plans the notifications of the tasks of the open vaults and handles what the user does with them (docs/07,
/// "Termín a notifikace"). The plan comes from `TaskReminderPlanner`; the system is reached only through
/// `TaskNotificationCenter`.
///
/// The plan is made again when the index of a vault changes, when the preferences, the time zone, the clock or the
/// day change and when the Mac wakes up. Nothing is planned (and nobody is asked for permission) while there is
/// nothing to plan.
@MainActor
@Observable
public final class TaskNotificationService {
    public var preferences: TaskNotificationPreferences {
        didSet {
            guard preferences != oldValue else { return }
            preferences.save(to: defaults)
            if preferences.snoozeMinutes != oldValue.snoozeMinutes { center.configureActions(strings()) }
            refresh()
        }
    }
    /// What the system says (after the last planning).
    public private(set) var authorization: NotificationAuthorization = .notDetermined
    /// The reminders that were handed to the system the last time.
    public private(set) var scheduled: [ScheduledReminder] = []
    /// What went wrong with the buttons of notifications (the task changed, the note is locked or cannot be written)
    /// that the user has not seen yet, oldest first. Actions run in the background, so a failure waits until the user
    /// confirms it (``dismissActionFailure(_:)``); a later action never removes it.
    public private(set) var actionFailures: [TaskActionFailure] = []
    /// The text of the newest failure that waits.
    public var lastActionFailure: String? { actionFailures.last?.message }

    /// Whether the system dialog for the permission may be shown now. It cannot be shown to an app in the background
    /// (iOS), so the plan made there waits for the app to come to the front.
    @ObservationIgnored public var mayAskPermission: @MainActor () -> Bool = { true }
    /// Called after a click on a notification opened its note, so the window can bring the note to the screen.
    @ObservationIgnored public var noteOpened: (@MainActor (VaultSession) -> Void)?
    /// Opens a vault that no window has open, for a button pressed while the app is in the background (iOS): there is
    /// no window to open it, and the app is suspended again when the response is done. `nil` (the default, or returned
    /// by the closure): the response waits for a window.
    @ObservationIgnored public var openForAction: (@MainActor (UUID) async -> BackgroundVault?)?
    /// Sends what a button wrote to the synchronization of the vault. `false`: it did not get there, and the vault stays
    /// in ``unsentVaults``.
    @ObservationIgnored public var sendChanges: @MainActor (VaultSession) async -> Bool = { session in
        await session.sync?.sendWrittenChanges() ?? true
    }

    /// The tasks of `session` were changed or synchronized, also without a window (iOS: the badge of the app icon).
    @ObservationIgnored public var tasksChanged: @MainActor (VaultSession) async -> Void = { _ in }

    /// A change of a button waits to be sent: the app arranges the retry right away (iOS).
    @ObservationIgnored public var changeWaits: @MainActor (VaultSession) -> Void = { _ in }

    @ObservationIgnored private let center: any TaskNotificationCenter
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let strings: @MainActor () -> TaskNotificationStrings
    @ObservationIgnored let now: @MainActor () -> Date
    @ObservationIgnored let timeZone: @MainActor () -> TimeZone
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private var sessions: [ObjectIdentifier: VaultSession] = [:]
    /// The attached windows in the order they came (observed: it decides which window shows a failure).
    private var attachOrder: [VaultSession] = []
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var running = false
    /// The callers of ``replan()`` that came while a plan was being made.
    @ObservationIgnored private var planWaiters: [CheckedContinuation<Void, Never>] = []
    /// The vault of the window the user used last (iOS): a notification opens its note there.
    @ObservationIgnored private weak var activeSession: VaultSession?
    /// Sessions opened without a window: they are planned for, but never show a note.
    @ObservationIgnored private var windowless = Set<ObjectIdentifier>()
    /// How many times each vault has been marked as unsent.
    @ObservationIgnored private var sendNumbers: [UUID: Int] = [:]
    @ObservationIgnored private var again = false
    @ObservationIgnored private var handedOver = false
    private var waiting: [TaskNotificationResponse] = []
    /// Responses that are being carried out; a window must not switch vaults under them.
    @ObservationIgnored private var inFlight = 0
    /// Changes whenever a vault gets ready, waiting responses are replayed or one is carried out, so a window can
    /// ask again what to open (``vaultToOpen(current:isOpening:)``).
    public private(set) var revision = 0
    /// The vault that one window has taken to open; no other window takes anything until it is released.
    @ObservationIgnored private var claimedVaultID: UUID?
    @ObservationIgnored private var replenishTask: Task<Void, Never>?
    /// When the plan is made again because the reminders handed over have fired (only set while more tasks are
    /// waiting than the limit lets through).
    public private(set) var nextReplenish: Date?

    /// The notifications after which the plan is out of date: the time zone, the clock and the day changed.
    static let clockNotifications: [Notification.Name] = [
        .NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange,
    ]

    public init(
        center: any TaskNotificationCenter, defaults: UserDefaults = .standard,
        strings: @escaping @MainActor () -> TaskNotificationStrings,
        notifications: NotificationCenter = .default, now: @escaping @MainActor () -> Date = { Date() },
        timeZone: @escaping @MainActor () -> TimeZone = { .autoupdatingCurrent },
        debounce: Duration = .milliseconds(300)
    ) {
        self.center = center
        self.defaults = defaults
        self.strings = strings
        self.now = now
        self.timeZone = timeZone
        self.debounce = debounce
        self.preferences = TaskNotificationPreferences.load(from: defaults)
        center.configureActions(strings())
        center.onResponse = { [weak self] response in await self?.receive(response) }
        for name in Self.clockNotifications {
            observers.append(
                notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                })
        }
        #if canImport(AppKit)
        observers.append(
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        #endif
    }

    // MARK: Vaults

    /// Starts planning the tasks of `session`.
    public func attach(_ session: VaultSession) {
        guard sessions.updateValue(session, forKey: ObjectIdentifier(session)) == nil else { return }
        attachOrder.append(session)
        watch(session)
        flushWaiting()
        refresh()
    }

    /// The window of `session` is the one the user is looking at: of several windows of a vault, it shows the note of
    /// a notification.
    /// A window that just switched vaults says so before it attaches the new session.
    public func activate(_ session: VaultSession) {
        activeSession = session
        guard !waiting.isEmpty else { return }
        // A click that waited may be for the window that has just come to the front. A window that has not attached its
        // new session yet gets it with the attach.
        if sessions[ObjectIdentifier(session)] != nil { flushWaiting() } else { revision += 1 }
    }

    /// The vault is closed: its tasks no longer count (what is already scheduled stays with the system).
    /// - Parameter keepingFailures: a vault opened only for a button keeps its failure for the window that opens it.
    public func detach(_ session: VaultSession, keepingFailures: Bool = false) {
        sessions[ObjectIdentifier(session)] = nil
        windowless.remove(ObjectIdentifier(session))
        attachOrder.removeAll { $0 === session }
        // The last window of the vault is gone: a failure that nobody saw is not shown days later.
        if !keepingFailures, !attachOrder.contains(where: { $0.vault.id == session.vault.id }) {
            actionFailures.removeAll { $0.vaultID == session.vault.id }
        }
        // A click that waited for the window that is gone goes to another one.
        if !waiting.isEmpty { flushWaiting() }
    }

    private func watch(_ session: VaultSession) {
        let key = ObjectIdentifier(session)
        withObservationTracking {
            _ = session.indexRevision
            _ = session.indexState
            _ = session.isLoading
        } onChange: { [weak self, weak session] in
            Task { @MainActor in
                guard let self, let session, self.sessions[key] === session else { return }
                self.flushWaiting()
                self.refresh()
                self.watch(session)
            }
        }
    }

    // MARK: Planning

    /// Plans again soon (changes that come in a burst give one plan).
    public func refresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self, debounce] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            await self?.replan()
        }
    }

    /// Plans now. A call while a plan is being made makes sure another one follows and returns after it.
    public func replan() async {
        if running {
            again = true
            await withCheckedContinuation { planWaiters.append($0) }
            return
        }
        running = true
        repeat {
            again = false
            await plan()
        } while again
        running = false
        let waiters = planWaiters
        planWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    /// Plans from the files as they are now: the indexes are brought up to date first. For the moments after which the
    /// app may not run for a long time (it leaves the foreground, a background synchronization is over), when the
    /// watcher may not have told the index about the last changes yet.
    public func replanFromDisk() async {
        refreshTask?.cancel()
        for session in attachOrder { await session.bringIndexUpToDate() }
        await replan()
    }

    /// Plans with the vault of `session` too, a session that no window shows (the background synchronization of iOS).
    public func replanFromDisk(adding session: VaultSession) async {
        await withWindowless(session) {}
    }

    private func withWindowless(_ session: VaultSession, _ work: () async -> Void) async {
        windowless.insert(ObjectIdentifier(session))
        attach(session)
        await work()
        await replanFromDisk()
        await tasksChanged(session)
        detach(session, keepingFailures: true)
    }

    /// Reads what the system says about the permission (a settings screen shows it, also when nothing is planned).
    public func refreshAuthorization() async {
        authorization = await center.authorization()
    }

    private func plan() async {
        guard preferences.enabled else {
            // Switching off removes what is planned, also when no vault is open (the last window was closed) and
            // when the app starts with the switch off (what an earlier run left is removed once).
            if !handedOver || !scheduled.isEmpty {
                await center.replacePending(with: [], ofVaults: nil)
                handedOver = true
                scheduled = []
            }
            return
        }
        guard !sessions.isEmpty else { return }
        // While an index is still being built it knows only part of the tasks: the old plan stays. A vault whose
        // index failed has no tasks to give (and will not have any soon): it is left out, the others are planned.
        let failed = sessions.values.filter { session in
            if case .failed = session.indexState { return true }
            return false
        }
        let open = sessions.values.filter { session in
            if case .failed = session.indexState { return false }
            return true
        }
        guard !open.isEmpty, open.allSatisfy({ $0.indexState == .ready }) else { return }
        let moment = now()
        let zone = timeZone()
        var candidates: [ReminderCandidate] = []
        var owners: [String: (vault: UUID, noteName: String)] = [:]
        for session in open {
            let found = await Self.candidates(
                of: session, now: moment, timeZone: zone, settings: preferences.reminderSettings)
            for candidate in found {
                owners[candidate.id] = (session.vault.id, LockedNoteName.stem(VaultPath.name(of: candidate.notePath)))
                candidates.append(candidate)
            }
        }
        let settings = preferences.reminderSettings
        let planned = TaskReminderPlanner.plan(candidates, now: moment, timeZone: zone, settings: settings)
        var reminders = planned.compactMap { reminder in
            owners[reminder.id].map {
                ScheduledReminder(vaultID: $0.vault, reminder: reminder, noteName: $0.noteName)
            }
        }
        // What is already scheduled for a vault whose index failed stays (replacing the pending requests would
        // delete it), as long as it has not fired; the limit holds for all of it.
        let failedIDs = Set(failed.map(\.vault.id))
        let kept = scheduled.filter { failedIDs.contains($0.vaultID) && $0.reminder.fireDate > moment }
        if !kept.isEmpty {
            reminders = Array(
                (reminders + kept).sorted { $0.reminder.fireDate < $1.reminder.fireDate }.prefix(settings.limit))
        }
        if !reminders.isEmpty {
            // The permission is asked for when there is something to remind of, not before.
            var status = await center.authorization()
            if status == .notDetermined, mayAskPermission() {
                status = await center.requestAuthorization() ? .authorized : .denied
            }
            authorization = status
            guard status == .authorized else { return }
        }
        if !handedOver || reminders != scheduled {
            // Without a window only the vaults opened for the moment are known: the others keep what they have, and
            // the next plan with a window is handed over whole.
            let only = windows.isEmpty ? Set(open.map(\.vault.id)) : nil
            await center.replacePending(with: reminders, ofVaults: only)
            handedOver = only == nil
            scheduled = reminders
        }
        scheduleReplenish(after: reminders, limit: settings.limit, now: moment)
        await removeFinishedFromTheNotificationCenter()
    }

    /// More tasks than the limit lets through are waiting: plans again right after the first reminder fires, so the
    /// queue of the system stays filled while the app keeps running.
    private func scheduleReplenish(after reminders: [ScheduledReminder], limit: Int, now moment: Date) {
        replenishTask?.cancel()
        replenishTask = nil
        nextReplenish = nil
        guard reminders.count >= limit, let first = reminders.map(\.reminder.fireDate).min() else { return }
        let at = first.addingTimeInterval(1)
        nextReplenish = at
        let delay = max(at.timeIntervalSince(moment), 1)
        replenishTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    /// A task that was done (here or on another device) takes its delivered notification away (docs/07).
    private func removeFinishedFromTheNotificationCenter() async {
        var stale: [DeliveredReminder] = []
        for delivered in await center.deliveredReminders() {
            guard let session = sessions.values.first(where: { $0.vault.id == delivered.vaultID }),
                session.indexState == .ready, let index = session.index
            else { continue }
            let task = try? await index.task(id: delivered.taskID)
            if let task, task.task.state == .open || task.task.state == .inProgress { continue }
            stale.append(delivered)
        }
        if !stale.isEmpty { await center.removeDelivered(stale) }
    }

    /// The tasks of `session` that may need a reminder, from the index: the ones due today or earlier (only the
    /// recurring ones of those that are late) and the ones due in the next year.
    ///
    /// There is no limit on the query: the order of the index puts tasks without a time first, so a limit could
    /// cut off exactly the ones that may remind. The planner applies its own limit after it filtered.
    static func candidates(
        of session: VaultSession, now: Date, timeZone: TimeZone, settings: ReminderSettings
    ) async -> [ReminderCandidate] {
        guard let index = session.index, let context = TaskViewContext(now: now, timeZone: timeZone) else { return [] }
        var upcoming = TaskQuery(view: .upcoming)
        upcoming.upcomingDays = 366
        let groups =
            ((try? await index.tasks(TaskQuery(view: .today), context: context)) ?? [])
            + ((try? await index.tasks(upcoming, context: context)) ?? [])
        var seen = Set<String>()
        var result: [ReminderCandidate] = []
        for task in groups.flatMap(\.tasks) where seen.insert(task.id).inserted {
            let item = task.task
            // A date without a time and no default time: this task never reminds.
            if item.due?.time == nil, settings.defaultTime == nil { continue }
            result.append(
                ReminderCandidate(
                    id: task.id, notePath: task.notePath, line: task.line, source: item.source, text: item.text,
                    state: item.state, due: item.due, recurrence: item.recurrence, priority: item.priority,
                    isLocked: LockedNoteName.isLocked(VaultPath.name(of: task.notePath))))
        }
        return result
    }

    // MARK: Responses

    /// A click on a notification or on one of its buttons. A response that arrives before its vault is open (the
    /// button launched the app) waits for it.
    @discardableResult
    public func handle(_ response: TaskNotificationResponse) -> Task<Void, Never>? {
        let session = target(of: response)
        guard let session, Self.isReady(session) else {
            waiting.append(response)
            if waiting.count > 20 { waiting.removeFirst() }
            // A window that is just sitting there has to ask again (a response for a vault that is not open).
            revision += 1
            return nil
        }
        inFlight += 1
        return Task {
            await carryOut(response, in: session)
            inFlight -= 1
            revision += 1
        }
    }

    /// ``handle(_:)`` for the system: returns when the response is carried out, so the app is not suspended in the
    /// middle of a button, and the plan that follows from it (the next occurrence of a task) is made.
    public func receive(_ response: TaskNotificationResponse) async {
        guard case .action = response.kind else {
            await handle(response)?.value
            return
        }
        let shown = session(of: response.vaultID).map(Self.isReady) == true
        if !shown, let background = await openForAction?(response.vaultID) {
            await withWindowless(background.session) {
                await background.session.waitForIndex()
                await carryOut(response, in: background.session)
            }
            background.close()
        } else {
            await handle(response)?.value
        }
    }

    /// A response in a session that is ready. What a button wrote is planned from and sent at once: the app may be
    /// suspended before the pause of the synchronization is over.
    private func carryOut(_ response: TaskNotificationResponse, in session: VaultSession) async {
        guard await perform(response, in: session) else { return }
        // Before the replanning: it may take longer than the app has left.
        markUnsent(session.vault.id)
        changeWaits(session)
        await replanFromDisk()
        await tasksChanged(session)
        await send(session)
    }

    // MARK: Changes to send

    private static let unsentKey = "taskNotifications.unsentVaults"

    /// The vaults with a change of a button that has not reached the synchronization. Kept across launches: the time of
    /// the app may end in the middle of sending.
    public var unsentVaults: Set<UUID> {
        Set((defaults.stringArray(forKey: Self.unsentKey) ?? []).compactMap(UUID.init(uuidString:)))
    }

    /// Sends the changes of the vault of `session`; it is in ``unsentVaults`` until that succeeded.
    public func send(_ session: VaultSession) async {
        let vaultID = session.vault.id
        let number = markUnsent(vaultID)
        // A newer change may have come meanwhile: only the latest mark is cleared by its send.
        if await sendChanges(session), sendNumbers[vaultID] == number { setUnsent(vaultID, false) }
    }

    /// The run of a background refresh. A change that waits stays in ``unsentVaults`` unless it is known to be on the
    /// server: a run that did not happen or left files out reports no failure either.
    public func synchronize(_ session: VaultSession) async {
        if unsentVaults.contains(session.vault.id) {
            await send(session)
        } else {
            await session.sync?.syncNow()
        }
    }

    /// Returns the number of this mark of the vault.
    @discardableResult
    private func markUnsent(_ vaultID: UUID) -> Int {
        setUnsent(vaultID, true)
        let number = sendNumbers[vaultID, default: 0] + 1
        sendNumbers[vaultID] = number
        return number
    }

    /// The vault was sent some other way, or it is not remembered any more.
    public func forgetUnsent(_ vaultID: UUID) { setUnsent(vaultID, false) }

    private func setUnsent(_ vaultID: UUID, _ unsent: Bool) {
        var vaults = unsentVaults
        if unsent { vaults.insert(vaultID) } else { vaults.remove(vaultID) }
        defaults.set(vaults.map(\.uuidString).sorted(), forKey: Self.unsentKey)
    }

    /// The session that answers for the vault: the one of the window used last, otherwise the one attached first.
    private func session(of vaultID: UUID) -> VaultSession? {
        if let activeSession, activeSession.vault.id == vaultID, sessions[ObjectIdentifier(activeSession)] != nil {
            return activeSession
        }
        return windows.first { $0.vault.id == vaultID }
    }

    private var windows: [VaultSession] { attachOrder.filter { !windowless.contains(ObjectIdentifier($0)) } }

    /// The window of the user: the one of ``activate(_:)`` while it is attached (iOS; the Mac does not say).
    private var frontWindow: VaultSession? {
        activeSession.flatMap { sessions[ObjectIdentifier($0)] == nil ? nil : $0 }
    }

    /// The session a response is carried out in, or `nil` when it has to wait. A click shows its note in the window
    /// of the user, which switches vaults for it, also when another window has the vault of the note.
    private func target(of response: TaskNotificationResponse) -> VaultSession? {
        guard response.kind == .open else { return session(of: response.vaultID) }
        if let frontWindow { return frontWindow.vault.id == response.vaultID ? frontWindow : nil }
        // A window is opening the vault for it: it must not go to another one meanwhile.
        return claimedVaultID == response.vaultID ? nil : session(of: response.vaultID)
    }

    /// Whether a click on a notification still waits for its note: a window must not restore another one over it.
    public var hasWaitingOpen: Bool { waiting.contains { $0.kind == .open } }

    /// The vault of the oldest waiting response that no window has open (a click: that the window of the user does not
    /// show): the app has to open it, or the response waits for ever.
    public var requestedVaultID: UUID? { requested?.vaultID }

    private var requested: TaskNotificationResponse? {
        let open = Set(windows.map(\.vault.id))
        return waiting.first { response in
            if response.kind == .open, let frontWindow { return frontWindow.vault.id != response.vaultID }
            return !open.contains(response.vaultID)
        }
    }

    /// The vault a window should open now, or `nil`. One vault at a time: nothing while the window is opening a
    /// vault, while its vault is still loading, has responses to replay or is carrying them out (switching would
    /// stop the vault under them). Asked again when `revision` or the end of an opening changes.
    public func vaultToOpen(current: VaultSession?, isOpening: Bool) -> UUID? {
        guard !isOpening, inFlight == 0, claimedVaultID == nil, let response = requested else { return nil }
        let wanted = response.vaultID
        if let current {
            // Only the window of the user switches for a click.
            if response.kind == .open, let frontWindow, frontWindow !== current { return nil }
            guard Self.isReady(current), !waiting.contains(where: { $0.vaultID == current.vault.id }),
                // An error of the vault is shown in its window; switching would remove it unseen.
                !actionFailures.contains(where: { $0.vaultID == current.vault.id })
            else { return nil }
            if current.vault.id == wanted { return nil }
        }
        return wanted
    }

    /// ``vaultToOpen(current:isOpening:)`` for the window that goes on to open the vault: the vault is reserved
    /// for it (before its first `await`) so no other window takes it too. The window calls
    /// ``finishOpening(_:opened:)`` when it is done.
    public func claimVaultToOpen(current: VaultSession?, isOpening: Bool) -> UUID? {
        guard let id = vaultToOpen(current: current, isOpening: isOpening) else { return nil }
        claimedVaultID = id
        return id
    }

    /// The window has finished opening the claimed vault; a vault that did not open is not asked for again.
    public func finishOpening(_ id: UUID, opened: Bool) {
        if claimedVaultID == id { claimedVaultID = nil }
        if !opened { waiting.removeAll { $0.vaultID == id } }
        revision += 1
    }

    /// Replays the responses that waited for their vault to be ready.
    private func flushWaiting() {
        revision += 1
        let queued = waiting
        waiting = []
        for response in queued { handle(response) }
    }

    /// The failure of an action waits for the window of its vault.
    func fail(_ message: String, in vault: UUID) {
        // The vault was closed while the action ran: nobody is left to see it, and it must not come back with the vault.
        guard attachOrder.contains(where: { $0.vault.id == vault }) else { return }
        actionFailures.append(TaskActionFailure(message: message, vaultID: vault))
    }

    /// The user has seen this failure.
    public func dismissActionFailure(_ id: UUID) {
        actionFailures.removeAll { $0.id == id }
        revision += 1
    }

    /// The failure that `session` shows now: the oldest one of its vault, and only in the window that was attached
    /// first when the vault is open in several (the others stay quiet).
    public func failureToShow(in session: VaultSession) -> TaskActionFailure? {
        guard let first = attachOrder.first(where: { $0.vault.id == session.vault.id }), first === session else {
            return nil
        }
        return actionFailures.first { $0.vaultID == session.vault.id }
    }
}

extension TaskNotificationService {
    /// The vault has been scanned and its index is built (or there is none): a response can find its note.
    private static func isReady(_ session: VaultSession) -> Bool {
        !session.isLoading && session.indexState != .building
    }
}

/// A vault opened only to carry out a button of a notification, and how to close it again.
public struct BackgroundVault {
    public let session: VaultSession
    public let close: @MainActor () -> Void

    public init(session: VaultSession, close: @escaping @MainActor () -> Void) {
        self.session = session
        self.close = close
    }
}

/// A notification action that did not change the task, with the reason for the user.
public struct TaskActionFailure: Equatable, Identifiable, Sendable {
    public let id = UUID()
    /// A localized text.
    public let message: String
    public let vaultID: UUID
}
