import Foundation
import MarkdownKit
import TasksKit
import VaultKit

/// A habit note as a write of the snapshot read it.
struct ReadHabit: Sendable {
    let habit: Habit
    let noteID: String?
}

extension WidgetSnapshotWriter {
    /// Reads the habit notes off the main thread; an open note is taken from its editor, which has the newest text.
    func readHabits(_ paths: [String], of session: VaultSession, today: TaskDate) async -> [ReadHabit] {
        let vault = session.vault
        let open = Dictionary(
            paths.compactMap { path in session.editor(holding: path).map { (path, $0.editor.text) } },
            uniquingKeysWith: { first, _ in first })
        return await OffMain.job {
            paths.compactMap { path -> ReadHabit? in
                guard let text = open[path] ?? (try? vault.readNote(at: path)),
                    let habit = Habit(path: path, text: text, today: today)
                else { return nil }
                let noteID: String? = if case .valid(let id) = NoteIdentity.state(in: text) { id } else { nil }
                return ReadHabit(habit: habit, noteID: noteID)
            }
        }.value
    }

    /// The habits of the snapshot, every day of it judged. The ones planned on its first day come first, so that
    /// the limit does not leave them out; then by name.
    static func items(_ found: [ReadHabit], from today: TaskDate, vaultID: UUID) -> [WidgetSnapshot.Habit] {
        let sorted = found.map { (read: $0, isPlanned: $0.habit.on(today).status.isPlannedToday) }
            .sorted {
                $0.isPlanned == $1.isPlanned ? Habit.precedes($0.read.habit, $1.read.habit) : $0.isPlanned
            }
        return sorted.prefix(WidgetSnapshot.habitLimit).map { entry in
            var days: [String: WidgetSnapshot.Habit.Day] = [:]
            for offset in 0...WidgetSnapshot.daysAhead {
                guard let date = today.adding(days: offset) else { continue }
                let habit = entry.read.habit.on(date)
                let mark = HabitMark(habit.status)
                days[date.description] = WidgetSnapshot.Habit.Day(
                    mark: WidgetSnapshot.Habit.Mark(mark), detail: HabitText.todayDetail(habit),
                    state: HabitText.state(mark), isPlanned: habit.status.isPlannedToday,
                    isChecked: habit.status.isCheckedToday)
            }
            return WidgetSnapshot.Habit(
                path: VaultPath.normalized(entry.read.habit.path), note: entry.read.noteID,
                name: String(entry.read.habit.name.prefix(200)),
                link: entry.read.noteID.flatMap { NoteLink(vaultID: vaultID, noteID: $0)?.urlString }, days: days)
        }
    }
}

extension WidgetSnapshot.Habit.Mark {
    init(_ mark: HabitMark) {
        self =
            switch mark {
            case .done: .done
            case .doneToday: .doneToday
            case .open: .open
            case .urgent: .urgent
            case .missed: .missed
            }
    }
}
