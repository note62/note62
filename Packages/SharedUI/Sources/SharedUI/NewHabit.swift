import Foundation
import TasksKit
import VaultKit

// New Habit… of the menu for a new note (#1428): an ordinary note with the goal in the key `habit` (docs/07).

/// How often the habit of the dialog is meant to happen, and what goes with each choice.
public struct HabitDraft: Sendable, Equatable {
    public enum Frequency: CaseIterable, Sendable {
        case daily, weekdays, weekly, perWeek, perMonth
    }

    public var frequency: Frequency = .daily
    public var weekdays: Set<TaskWeekday> = []
    public var timesPerWeek = 3
    public var timesPerMonth = 10

    public init() {}

    /// Nil while chosen days have no day.
    public var goal: HabitGoal? {
        switch frequency {
        case .daily: .daily
        case .weekdays: weekdays.isEmpty ? nil : .weekdays(TaskWeekday.allCases.filter(weekdays.contains))
        case .weekly: .perWeek(1)
        case .perWeek: .perWeek(timesPerWeek)
        case .perMonth: .perMonth(timesPerMonth)
        }
    }

    /// The text of the new note.
    public var noteText: String? { goal.map { "---\nhabit: \($0.text)\n---\n" } }
}

/// Why a note of a folder is no habit, so that none is made there.
public enum HabitFolderRefusal: Sendable, Equatable {
    case protected, templates, archive, localTasks

    public var message: String {
        switch self {
        case .protected: String(localized: "A note in a protected folder cannot be a habit.")
        case .templates: String(localized: "A template cannot be a habit.")
        case .archive: String(localized: "A note in the archive cannot be a habit.")
        case .localTasks: String(localized: "A note in a folder with tasks only in notes cannot be a habit.")
        }
    }
}

extension VaultSession {
    /// The same places the list of habits leaves out (docs/07).
    public func habitRefusal(inFolder folder: String) -> HabitFolderRefusal? {
        if isInLockedFolder(folder) { return .protected }
        // A note of the folder, so that the folder itself counts too.
        let note = VaultPath.folded(VaultPath.join(folder, "habit.md"))
        func holds(_ excluded: String) -> Bool {
            !excluded.isEmpty && VaultPath.isDescendant(note, of: VaultPath.folded(excluded))
        }
        if TemplatesFolder(settings.templatesFolder, in: vault).contains(VaultPath.join(folder, "habit.md")) {
            return .templates
        }
        if let archive = archiveFolder, holds(archive) { return .archive }
        if vault.folderRoles.localTaskFolders.contains(where: holds) { return .localTasks }
        return nil
    }

    /// Writes the note of a new habit and lists it at once, so that its detail has it. An existing note is never
    /// replaced. Returns its path, or `nil` when nothing was made.
    public func createHabit(named name: String, draft: HabitDraft, in folder: String) async -> String? {
        guard habitRefusal(inFolder: folder) == nil, let text = draft.noteText,
            let path = await createNote(named: name, in: folder, text: text, opening: false)
        else { return nil }
        listNewHabit(atPath: path, text: text)
        return path
    }
}
