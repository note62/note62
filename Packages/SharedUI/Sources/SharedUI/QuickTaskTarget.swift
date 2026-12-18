import Foundation
import TasksKit
import VaultKit

/// Where the quick entry window (docs/07, "Rychlé zadání") writes the task. The choice is remembered.
public enum QuickTaskTarget: String, CaseIterable, Sendable {
    /// Today's daily note (the Inbox when the daily notes are off).
    case today
    /// `Tasks.md` in the Inbox folder.
    case inbox
    /// The note that is open in the vault now (today's note when none is).
    case lastNote

    public static let storageKey = "quickTaskTarget"

    /// The stored choice; today's note when nothing (or something unknown) is stored.
    public static func stored(_ defaults: UserDefaults = .standard) -> QuickTaskTarget {
        defaults.string(forKey: storageKey).flatMap(QuickTaskTarget.init(rawValue:)) ?? .today
    }

    /// Whether `path` is a Markdown note (not a diagram or a CSV file that is open as text).
    static func isMarkdown(_ path: String) -> Bool {
        ["md", "markdown"].contains((path as NSString).pathExtension.lowercased())
    }

    public func store(_ defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.storageKey)
    }
}

/// How the quick entry window writes what its chips show.
public enum QuickTaskFormat {
    /// The due date of a chip in the format of the language and region (cs: `pá 20. 12.`, en: `Fri, 12/20`), with
    /// the time when the task has one.
    public static func dueLabel(_ due: TaskDue, locale: Locale = .current) -> String {
        guard let date = TaskDates.date(due.date) else { return due.description }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = TaskDates.calendar
        formatter.setLocalizedDateFormatFromTemplate("EEEdM")
        let day = formatter.string(from: date)
        guard let time = due.time else { return day }
        return day + " " + time.description
    }

    /// The name of the note a task went to, for the confirmation: the file name without the extension.
    public static func noteName(_ path: String) -> String {
        (VaultPath.name(of: path) as NSString).deletingPathExtension
    }
}

extension VaultSession {
    /// Adds one open task to the note `target` names.
    /// - Returns: the path of the note.
    @discardableResult
    public func captureTask(_ text: String, to target: QuickTaskTarget) async throws -> String {
        switch target {
        case .today: return try await captureTaskToToday(text)
        case .inbox: return try await captureTask(text)
        case .lastNote:
            // A diagram or a CSV open as text is no place for a task: today's note then.
            guard let path = openNotePath, QuickTaskTarget.isMarkdown(path) else {
                return try await captureTaskToToday(text)
            }
            return try await captureTask(text, appendingTo: path)
        }
    }
}
