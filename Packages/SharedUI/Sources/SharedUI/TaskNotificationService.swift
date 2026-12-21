import EditorKit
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

    @ObservationIgnored private let center: any TaskNotificationCenter
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let strings: @MainActor () -> TaskNotificationStrings
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let timeZone: @MainActor () -> TimeZone
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private var sessions: [ObjectIdentifier: VaultSession] = [:]
    /// The attached windows in the order they came (observed: it decides which window shows a failure).
    private var attachOrder: [VaultSession] = []
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var running = false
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
        center.onResponse = { [weak self] response in self?.handle(response) }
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

    /// The vault is closed: its tasks no longer count (what is already scheduled stays with the system).
    public func detach(_ session: VaultSession) {
        sessions[ObjectIdentifier(session)] = nil
        attachOrder.removeAll { $0 === session }
        // The last window of the vault is gone: a failure that nobody saw is not shown days later.
        if !attachOrder.contains(where: { $0.vault.id == session.vault.id }) {
            actionFailures.removeAll { $0.vaultID == session.vault.id }
        }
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

    /// Plans now. A call while a plan is being made only makes sure another one follows.
    public func replan() async {
        if running {
            again = true
            return
        }
        running = true
        defer { running = false }
        repeat {
            again = false
            await plan()
        } while again
    }

    private func plan() async {
        guard preferences.enabled else {
            // Switching off removes what is planned, also when no vault is open (the last window was closed) and
            // when the app starts with the switch off (what an earlier run left is removed once).
            if !handedOver || !scheduled.isEmpty {
                await center.replacePending(with: [])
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
            if status == .notDetermined { status = await center.requestAuthorization() ? .authorized : .denied }
            authorization = status
            guard status == .authorized else { return }
        }
        if !handedOver || reminders != scheduled {
            await center.replacePending(with: reminders)
            handedOver = true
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
    public func handle(_ response: TaskNotificationResponse) {
        let session = sessions.values.first(where: { $0.vault.id == response.vaultID })
        guard let session, Self.isReady(session) else {
            waiting.append(response)
            if waiting.count > 20 { waiting.removeFirst() }
            // A window that is just sitting there has to ask again (a response for a vault that is not open).
            revision += 1
            return
        }
        inFlight += 1
        Task {
            await perform(response, in: session)
            inFlight -= 1
            revision += 1
        }
    }

    /// The vault has been scanned and its index is built (or there is none): a response can find its note.
    private static func isReady(_ session: VaultSession) -> Bool {
        !session.isLoading && session.indexState != .building
    }

    /// The vault of the oldest waiting response that no window has open: the app has to open it, or the response
    /// waits for ever.
    public var requestedVaultID: UUID? {
        let open = Set(sessions.values.map(\.vault.id))
        return waiting.first { !open.contains($0.vaultID) }?.vaultID
    }

    /// The vault a window should open now, or `nil`. One vault at a time: nothing while the window is opening a
    /// vault, while its vault is still loading, has responses to replay or is carrying them out (switching would
    /// stop the vault under them). Asked again when `revision` or the end of an opening changes.
    public func vaultToOpen(current: VaultSession?, isOpening: Bool) -> UUID? {
        guard !isOpening, inFlight == 0, claimedVaultID == nil, let wanted = requestedVaultID else { return nil }
        if let current {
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
    private func fail(_ message: String, in vault: UUID) {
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

    private static var taskGoneText: String { String(localized: "The task is no longer where the notification says.") }

    /// A task of a locked note, or of one that is being locked, is not changed from a notification; the user is told.
    private func refusesLockedNote(_ path: String, in session: VaultSession) -> Bool {
        if LockedNoteName.isLocked(VaultPath.name(of: path)) {
            fail(
                String(localized: "The task is in a locked note, so the notification cannot change it."),
                in: session.vault.id)
            return true
        }
        return refusesWhileLocking(path, in: session)
    }

    /// A note that is being encrypted is replaced by its locked file, so a change written now would be lost.
    private func refusesWhileLocking(_ path: String, in session: VaultSession) -> Bool {
        guard session.isHeldByMove(path) else { return false }
        fail(String(localized: "The note is being locked, so nothing was written."), in: session.vault.id)
        return true
    }

    /// What the user is told when the write failed: the note began to be locked after the action had checked it (the
    /// vault refused the write), or the system's own text.
    private static func failureText(_ error: any Error) -> String {
        if case VaultError.noteBeingLocked = error {
            return String(localized: "The note is being locked, so nothing was written.")
        }
        return (error as NSError).localizedDescription
    }

    /// Saves what was typed in the open note and returns `line` of the file as the file has it after the save: the save
    /// may give the note what the editor adds (the stable ID, docs/02), and the line of the index is counted without it.
    private static func save(_ open: OpenNote, movingLine line: Int) -> Int {
        guard open.conflict == nil, open.isDirty else { return line }
        open.editor.repairForSave()
        let written = open.editor.editorLine(DiskLine(line))
        open.flushNow()
        return open.isDirty ? line : written.value
    }

    /// Does what the response asks for. Returns when the note is written (or when nothing was changed).
    public func perform(_ response: TaskNotificationResponse, in session: VaultSession) async {
        // The task may have moved or the note been renamed since the notification was planned: the index knows.
        // Only the place comes from the index: the line that was shown in the notification stays the one the action
        // looks for, so a task that was edited since (a new due date, done in the editor) is not changed by a
        // notification that no longer describes it.
        var path = response.notePath
        var line = response.line
        let source = response.source
        if let found = try? await session.index?.task(id: response.taskID) {
            path = found.notePath
            line = found.line
            // The task of this identity is finished or was edited: the notification describes something that is
            // gone, so a task with the same text elsewhere must not be taken for it.
            let alive = found.task.state == .open || found.task.state == .inProgress
            if case .action = response.kind, !alive || found.task.source != source {
                fail(Self.taskGoneText, in: session.vault.id)
                return
            }
        }
        switch response.kind {
        case .open:
            session.open(path, line: .disk(DiskLine(line)))
        case .action(let action):
            if refusesLockedNote(path, in: session) { return }
            if let open = session.openNote, VaultPath.normalized(open.path) == VaultPath.normalized(path) {
                // What was typed in the editor goes to the file first; the editor takes the change back. When it
                // cannot be written (a conflict nobody settled, a failed write) the file is not touched.
                line = Self.save(open, movingLine: line)
                guard open.conflict == nil, !open.isDirty else {
                    fail(
                        String(localized: "The note has unsaved changes that could not be written."),
                        in: session.vault.id)
                    return
                }
            }
            let context = ReminderActionContext(
                now: now(), timeZone: timeZone(), snooze: TimeInterval(preferences.snoozeMinutes * 60))
            let vault = session.vault
            let (path, line) = (path, line)
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<Bool, any Error> in
                Result {
                    // Only the line of the task changes: the note is read as bytes (the BOM stays), changed as text
                    // and replaced only while it is still what was read. A note that changed meanwhile is read and
                    // changed again, so a change of somebody else is never overwritten.
                    for _ in 0..<4 {
                        let (text, hasBOM) = try vault.readNoteKeepingBOM(at: path)
                        guard
                            let changed = action.apply(
                                to: text, line: line, expectedSource: source, context: context)
                        else { return false }
                        do {
                            try vault.replaceNote((hasBOM ? "\u{FEFF}" : "") + changed, at: path, ifUnchangedFrom: text)
                            return true
                        } catch VaultError.conflict {
                            continue
                        }
                    }
                    throw ActionConflict()
                }
            }.value
            switch outcome {
            case .success(true): await session.handle([.changed(path)])
            case .success(false): fail(Self.taskGoneText, in: vault.id)
            case .failure(is ActionConflict):
                fail(
                    String(
                        localized:
                            "The note was changed by someone else while the task was being changed. Nothing was overwritten."
                    ), in: vault.id)
            case .failure(let error): fail(Self.failureText(error), in: vault.id)
            }
        }
    }
}

/// The note kept changing under the action, so nothing was written.
private struct ActionConflict: Error {}

/// A notification action that did not change the task, with the reason for the user.
public struct TaskActionFailure: Equatable, Identifiable, Sendable {
    public let id = UUID()
    /// A localized text.
    public let message: String
    public let vaultID: UUID
}
