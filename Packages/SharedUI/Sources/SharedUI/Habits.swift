import Foundation
import Observation
import TasksKit
import VaultKit

/// A habit of the list (#1052): a note with the key `habit`, and how it stands today.
public struct Habit: Identifiable, Hashable, Sendable {
    public let path: String
    /// The name of the note without `.md`.
    public let name: String
    public let goal: HabitGoal
    /// The days of the record.
    public let days: Set<TaskDate>
    public private(set) var status: HabitStatus

    public var id: String { path }

    /// Nil when the text has no key `habit`.
    init?(path: String, text: String, today: TaskDate) {
        guard let goal = HabitGoal.of(note: text) else { return nil }
        self.path = path
        let file = VaultPath.name(of: path)
        name = file.lowercased().hasSuffix(".md") ? String(file.dropLast(3)) : file
        self.goal = goal
        days = HabitRecord(note: text).days
        status = HabitStatus(goal: goal, days: days, today: today)
    }

    func on(_ today: TaskDate) -> Habit {
        var habit = self
        habit.status = HabitStatus(goal: goal, days: days, today: today)
        return habit
    }

    /// By name, then by path: a check changes a state, never the order.
    static func precedes(_ a: Habit, _ b: Habit) -> Bool {
        let names = a.name.localizedStandardCompare(b.name)
        return names == .orderedSame ? a.path < b.path : names == .orderedAscending
    }
}

/// The habits of a session and the state of their reading.
@MainActor
@Observable
final class HabitStore {
    var habits: [Habit] = [] {
        didSet {
            let found = Set(habits.map(\.path))
            // Set only on a change, so that the rows with note icons are not drawn again with every check.
            if found != paths { paths = found }
        }
    }
    private(set) var paths: Set<String> = []
    var isRead = false
    /// The last check that was not written.
    var failure: TaskEditFailure?
    @ObservationIgnored var reading: Task<Void, Never>?
    @ObservationIgnored var readAgain = false
    /// Grows with every change the session made itself, so that a read started before it does not undo it.
    @ObservationIgnored var generation = 0
    /// Called for every note a read parses, on the thread that parses it (tests).
    @ObservationIgnored var willParse: (@Sendable () -> Void)?
}
