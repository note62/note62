import Foundation
import IndexKit
import TasksKit
import VaultKit

/// A task as Shortcuts shows it.
public struct IntentTask: Sendable, Equatable {
    /// The text without the due date, the priority and the tags.
    public let text: String
    /// The day, with the time when the task has one.
    public let due: Date?
    public let priority: TaskPriority?
    public let tags: [String]
    /// The note the task is in.
    public let note: IntentNote
}

// The lists Shortcuts and Siri get (docs/10, "App Intents"): what is protected or excluded is left out by the rules of
// ``intentNotes(matching:settings:limit:)``. A list is never short without a reason: when it cannot be made, it throws.
extension VaultSession {
    /// The notes with all the words of `query` in the title or the text, the best first.
    /// - Throws: ``NoteIntentFailure/empty`` without a word to look for, ``NoteIntentFailure/protectionUnclear``.
    public func intentFindNotes(
        _ query: String, limit: Int, settings: SpotlightSettings = SpotlightSettings()
    ) async throws -> [IntentNote] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw NoteIntentFailure.empty }
        guard let closed = foldersClosedToIntents() else { throw NoteIntentFailure.protectionUnclear }
        guard let index else { throw NoteIntentFailure.indexNotReady }
        let hits: [SearchHit]
        let vault = vault
        do {
            // A note locked a moment ago may still be in the index: it must not take the place of another one.
            hits = try await index.search(query, limit: limit, prefixLast: false) {
                Self.isOffered($0, closed: closed, settings: settings) && Self.isPlainOnDisk($0, in: vault)
            }
        } catch {
            throw NoteIntentFailure.failed
        }
        return await described(hits.map { ($0.note.path, $0.note.title) })
    }

    /// The open tasks of the view Today (docs/07): due today and those from before, in the order of the view.
    /// - Throws: ``NoteIntentFailure/protectionUnclear``.
    public func intentTasksForToday(
        now: Date = Date(), timeZone: TimeZone = .current, settings: SpotlightSettings = SpotlightSettings()
    ) async throws -> [IntentTask] {
        guard let closed = foldersClosedToIntents() else { throw NoteIntentFailure.protectionUnclear }
        guard let index else { throw NoteIntentFailure.indexNotReady }
        guard let context = TaskViewContext(now: now, timeZone: timeZone),
            let groups = try? await index.tasks(TaskQuery(view: .today), context: context)
        else { throw NoteIntentFailure.failed }
        let found = groups.flatMap(\.tasks).filter {
            Self.isOffered($0.notePath, closed: closed, settings: settings)
                && !vault.lockGate.isLocking($0.notePath)
        }
        var notes: [String: IntentNote?] = [:]
        var tasks: [IntentTask] = []
        for item in found {
            let path = item.notePath
            if notes[path] == nil {
                let title = (try? await index.note(atPath: path))?.title ?? VaultPath.name(of: path)
                notes[path] = .some(await described([(path, title)]).first)
            }
            guard let note = notes[path] ?? nil else { continue }
            tasks.append(
                IntentTask(
                    text: item.task.text, due: item.task.due.flatMap { Self.date($0, in: timeZone) },
                    priority: item.task.priority, tags: item.task.tags, note: note))
        }
        return tasks
    }

    private static func date(_ due: TaskDue, in timeZone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(
            from: DateComponents(
                year: due.date.year, month: due.date.month, day: due.date.day, hour: due.time?.hour,
                minute: due.time?.minute))
    }
}
