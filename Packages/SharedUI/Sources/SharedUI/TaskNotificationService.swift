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
    /// What went wrong with the last button of a notification (the task changed or the note cannot be written).
    public private(set) var lastActionFailure: String?

    @ObservationIgnored private let center: any TaskNotificationCenter
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let strings: @MainActor () -> TaskNotificationStrings
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let timeZone: @MainActor () -> TimeZone
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private var sessions: [ObjectIdentifier: VaultSession] = [:]
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var again = false
    @ObservationIgnored private var handedOver = false
    @ObservationIgnored private var waiting: [TaskNotificationResponse] = []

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
        watch(session)
        let ready = waiting
        waiting = []
        for response in ready { handle(response) }
        refresh()
    }

    /// The vault is closed: its tasks no longer count (what is already scheduled stays with the system).
    public func detach(_ session: VaultSession) {
        sessions[ObjectIdentifier(session)] = nil
    }

    private func watch(_ session: VaultSession) {
        let key = ObjectIdentifier(session)
        withObservationTracking {
            _ = session.indexRevision
            _ = session.indexState
        } onChange: { [weak self, weak session] in
            Task { @MainActor in
                guard let self, let session, self.sessions[key] === session else { return }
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
        // While an index is still being built it knows only part of the tasks: the old plan stays.
        let open = Array(sessions.values)
        guard open.allSatisfy({ $0.indexState == .ready }) else { return }
        let moment = now()
        let zone = timeZone()
        var candidates: [ReminderCandidate] = []
        var owners: [String: (vault: UUID, noteName: String)] = [:]
        for session in open {
            for candidate in await Self.candidates(of: session, now: moment, timeZone: zone) {
                owners[candidate.id] = (session.vault.id, LockedNoteName.stem(VaultPath.name(of: candidate.notePath)))
                candidates.append(candidate)
            }
        }
        let planned = TaskReminderPlanner.plan(
            candidates, now: moment, timeZone: zone, settings: preferences.reminderSettings)
        let reminders = planned.compactMap { reminder in
            owners[reminder.id].map {
                ScheduledReminder(vaultID: $0.vault, reminder: reminder, noteName: $0.noteName)
            }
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
        await removeFinishedFromTheNotificationCenter()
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
    static func candidates(of session: VaultSession, now: Date, timeZone: TimeZone) async -> [ReminderCandidate] {
        guard let index = session.index, let context = TaskViewContext(now: now, timeZone: timeZone) else { return [] }
        var upcoming = TaskQuery(view: .upcoming, limit: 500)
        upcoming.upcomingDays = 366
        let groups =
            ((try? await index.tasks(TaskQuery(view: .today), context: context)) ?? [])
            + ((try? await index.tasks(upcoming, context: context)) ?? [])
        var seen = Set<String>()
        var result: [ReminderCandidate] = []
        for task in groups.flatMap(\.tasks) where seen.insert(task.id).inserted {
            let item = task.task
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
        guard let session = sessions.values.first(where: { $0.vault.id == response.vaultID }) else {
            waiting.append(response)
            if waiting.count > 20 { waiting.removeFirst() }
            return
        }
        Task { await perform(response, in: session) }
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
        }
        switch response.kind {
        case .open:
            session.open(path, line: line)
        case .action(let action):
            guard !LockedNoteName.isLocked(VaultPath.name(of: path)) else { return }
            lastActionFailure = nil
            if let open = session.openNote, VaultPath.normalized(open.path) == VaultPath.normalized(path) {
                // What was typed in the editor goes to the file first; the editor takes the change back. When it
                // cannot be written (a conflict nobody settled, a failed write) the file is not touched.
                if open.conflict == nil { open.flushNow() }
                guard open.conflict == nil, !open.isDirty else {
                    lastActionFailure = "The note has unsaved changes that could not be written."
                    return
                }
            }
            let context = ReminderActionContext(
                now: now(), timeZone: timeZone(), snooze: TimeInterval(preferences.snoozeMinutes * 60))
            let vault = session.vault
            let (path, line) = (path, line)
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<Bool, any Error> in
                Result {
                    let text = try vault.readNote(at: path)
                    guard
                        let changed = action.apply(
                            to: text, line: line, expectedSource: source, context: context)
                    else { return false }
                    try vault.replaceNote(changed, at: path)
                    return true
                }
            }.value
            switch outcome {
            case .success(true): await session.handle([.changed(path)])
            case .success(false): lastActionFailure = "The task is no longer where the notification says."
            case .failure(let error): lastActionFailure = (error as NSError).localizedDescription
            }
        }
    }
}
