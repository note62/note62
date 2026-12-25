import Foundation
import IndexKit
import TasksKit

/// The numbers next to the task views in the sidebar (docs/09, docs/07): due today, overdue, in progress, postponed and
/// due in the next days, without a date, done in the last days, and all open tasks (the view by area). Each is the
/// number of tasks the view shows when opened (the view by priority: the open ones that have a priority).
/// ``highPriority`` is the open ones with `!!!`, a number of the status bar (docs/09), not of a view.
public struct TaskViewCounts: Sendable, Equatable {
    public var today = 0
    public var overdue = 0
    public var inProgress = 0
    public var postponed = 0
    public var upcoming = 0
    public var noDate = 0
    public var done = 0
    public var byArea = 0
    public var byPriority = 0
    public var highPriority = 0

    public init(
        today: Int = 0, overdue: Int = 0, inProgress: Int = 0, upcoming: Int = 0, noDate: Int = 0, done: Int = 0,
        byArea: Int = 0, byPriority: Int = 0, highPriority: Int = 0, postponed: Int = 0
    ) {
        self.today = today
        self.overdue = overdue
        self.inProgress = inProgress
        self.postponed = postponed
        self.upcoming = upcoming
        self.noDate = noDate
        self.done = done
        self.byArea = byArea
        self.byPriority = byPriority
        self.highPriority = highPriority
    }
}

extension VaultSession {
    /// Reads the counts again from the index (after every change of the index, and when the day, the time zone or
    /// the clock changes or the app comes back: the views are relative to today). `now` is for tests.
    public func refreshTaskCounts(now: Date = Date()) {
        // An index whose file was replaced on disk is opened again; its change brings us back here.
        if recoverIndexIfReplaced() { return }
        guard let index, let context = TaskViewContext(now: now, timeZone: .current) else { return }
        if enrichmentJob.taskTagsShown { refreshTaskTags() }
        // Reads that overlap may end in any order: an answer is dropped only when a newer question was answered
        // already (a newer one that failed does not take the older valid answer with it).
        enrichmentJob.taskCountsGeneration += 1
        let generation = enrichmentJob.taskCountsGeneration
        let doneDays = taskDoneDays
        Task { [weak self] in
            // One query counts all the numbers in SQL; no task is read or parsed. The done view counts the look back
            // that the view shows (``taskDoneDays``).
            let found: IndexedTaskCounts
            do {
                found = try await index.taskCounts(context: context, doneDays: doneDays)
            } catch {
                guard let self, generation > enrichmentJob.taskCountsApplied else { return }
                if recoverIndexIfReplaced() { return }
                enrichmentJob.taskCountsApplied = generation
                taskCountsFailure = (error as NSError).localizedDescription
                return
            }
            // `today` counts the tasks due today only; the overdue ones have their own number.
            let counts = TaskViewCounts(
                today: found.today, overdue: found.overdue, inProgress: found.inProgress, upcoming: found.upcoming,
                noDate: found.noDate, done: found.done, byArea: found.byArea,
                byPriority: found.byPriority, highPriority: found.highPriority,
                postponed: found.postponed)
            guard let self, generation > enrichmentJob.taskCountsApplied else { return }
            enrichmentJob.taskCountsApplied = generation
            taskCountsFailure = nil
            scheduleOverdueBoundary(context: context, now: now, dueTimes: found.dueTimesToday)
            guard counts != taskCounts else { return }
            taskCounts = counts
        }
    }
}

extension VaultSession {
    /// The done view got another look back: the "Done" number follows it, so it is the number of the view header.
    public func setTaskDoneDays(_ days: Int, now: Date = Date()) {
        guard days != taskDoneDays else { return }
        taskDoneDays = days
        refreshTaskCounts(now: now)
    }
}

extension VaultSession {
    /// The notifications after which "today" may be another day.
    static let dayChangeNotifications: [Notification.Name] = [
        .NSCalendarDayChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange,
    ]

    /// Refreshes the task counts when the day changes (midnight, waking from sleep, a new time zone, a changed clock).
    func startDayWatch() {
        guard dayObservers.isEmpty else { return }
        dayObservers = Self.dayChangeNotifications.map { name in
            dayNotifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dayDidChange() }
            }
        }
    }

    /// Ends what the session does on a timer or a notification.
    func stopPeriodicWatches() {
        stopDayWatch()
        enrichmentJob.linkAliases?.cancel()
        enrichmentJob.habits.reading?.cancel()
        stopSavedViewsWatch()
        stopSnippetsWatch()
        stopFolderRolesWatch()
    }

    /// A task due today at a time is overdue from that minute on, so the counts and the views are evaluated again
    /// then (and at midnight, when the day changes). A clock far from the real one (tests) sets no timer.
    func scheduleOverdueBoundary(context: TaskViewContext, now: Date, dueTimes: [TaskTime]) {
        overdueTimer?.cancel()
        overdueTimer = nil
        guard abs(now.timeIntervalSinceNow) < 60,
            let boundary = context.nextBoundary(after: now, timeZone: .current, dueTimes: dueTimes)
        else { return }
        overdueTimer = Task { [weak self] in
            // A little after the minute, so the clock has certainly reached it.
            try? await Task.sleep(for: .seconds(max(boundary.timeIntervalSinceNow, 0) + 0.2))
            guard !Task.isCancelled else { return }
            self?.dayDidChange()
        }
    }

    /// Today may be another day: the counts and every view relative to today are evaluated again, and so is the
    /// open view (what it shows and the day its edits use).
    func dayDidChange() {
        dayRevision += 1
        habitDayDidChange()
        refreshTaskCounts()
        refreshOpenView()
    }

    func stopDayWatch() {
        overdueTimer?.cancel()
        overdueTimer = nil
        dayObservers.forEach(dayNotifications.removeObserver)
        dayObservers = []
    }
}
