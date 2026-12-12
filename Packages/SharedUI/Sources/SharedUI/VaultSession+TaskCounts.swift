import Foundation
import IndexKit
import TasksKit

/// The numbers next to the task views in the sidebar (docs/09, docs/07): due today, overdue, in progress and
/// due in the next days.
public struct TaskViewCounts: Sendable, Equatable {
    public var today = 0
    public var overdue = 0
    public var inProgress = 0
    public var upcoming = 0

    public init(today: Int = 0, overdue: Int = 0, inProgress: Int = 0, upcoming: Int = 0) {
        self.today = today
        self.overdue = overdue
        self.inProgress = inProgress
        self.upcoming = upcoming
    }
}

extension VaultSession {
    /// Reads the counts again from the index (after every change of the index, and when the day, the time zone or
    /// the clock changes or the app comes back: the views are relative to today). `now` is for tests.
    public func refreshTaskCounts(now: Date = Date()) {
        guard let index, let context = TaskViewContext(now: now, timeZone: .current) else { return }
        refreshTaskTags(now: now)
        // Reads that overlap may end in any order: an answer is dropped only when a newer question was answered
        // already (a newer one that failed does not take the older valid answer with it).
        enrichmentJob.taskCountsGeneration += 1
        let generation = enrichmentJob.taskCountsGeneration
        Task { [weak self] in
            async let today = index.tasks(TaskQuery(view: .today), context: context)
            async let overdue = index.tasks(TaskQuery(view: .overdue), context: context)
            async let progress = index.tasks(TaskQuery(view: .inProgress), context: context)
            async let upcoming = index.tasks(TaskQuery(view: .upcoming), context: context)
            guard let today = try? await today, let overdue = try? await overdue, let progress = try? await progress,
                let upcoming = try? await upcoming
            else { return }
            func size(_ groups: [IndexedTaskGroup], kind: TaskGroupKind? = nil) -> Int {
                groups.filter { kind == nil || $0.kind == kind }.reduce(0) { $0 + $1.tasks.count }
            }
            // `today` counts the tasks due today only; the overdue ones have their own number.
            let counts = TaskViewCounts(
                today: size(today, kind: .today), overdue: size(overdue), inProgress: size(progress),
                upcoming: size(upcoming))
            guard let self, generation > enrichmentJob.taskCountsApplied else { return }
            enrichmentJob.taskCountsApplied = generation
            let dueTimes = today.filter { $0.kind == .today }.flatMap(\.tasks).compactMap { $0.task.due?.time }
            scheduleOverdueBoundary(context: context, now: now, dueTimes: dueTimes)
            guard counts != taskCounts else { return }
            taskCounts = counts
        }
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
        stopSavedViewsWatch()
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
