import Foundation
import IndexKit
import TasksKit
import VaultKit

extension TaskNotificationService {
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
}
