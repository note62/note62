import Foundation

extension WidgetSnapshot {
    /// One habit of the widget Habits (docs/10). The app judges every day the snapshot knows, so the widget needs
    /// no rules of goals and shows what the app would show.
    public struct Habit: Codable, Equatable, Sendable, Identifiable {
        /// The mark in the box, as in the app.
        public enum Mark: String, Codable, Sendable {
            case done, doneToday, open, urgent, missed
        }

        public struct Day: Codable, Equatable, Sendable {
            public var mark: Mark
            /// The goal and, where the period is longer than the day, the progress; and the mark in words. Both in
            /// the language of the app.
            public var detail: String
            public var state: String
            public var isPlanned: Bool
            public var isChecked: Bool

            public init(mark: Mark, detail: String, state: String, isPlanned: Bool, isChecked: Bool) {
                self.mark = mark
                self.detail = detail
                self.state = state
                self.isPlanned = isPlanned
                self.isChecked = isChecked
            }
        }

        public var path: String
        /// The stable ID of the note, where it has one.
        public var note: String?
        public var name: String
        /// `note62://open?…` of the note.
        public var link: String?
        /// By `yyyy-MM-dd`, from the day of writing to ``WidgetSnapshot/through``.
        public var days: [String: Day]
        public var id: String { path }

        public init(path: String, note: String? = nil, name: String, link: String? = nil, days: [String: Day]) {
            self.path = path
            self.note = note
            self.name = name
            self.link = link
            self.days = days
        }
    }

    public struct HabitRow: Equatable, Sendable, Identifiable {
        public var habit: Habit
        public var day: Habit.Day
        public var id: String { habit.path }
    }

    /// Which habits the widget lists: every one planned on the day, the checked and met ones too (the choice of
    /// the owner).
    private static func isListed(_ day: Habit.Day) -> Bool { day.isPlanned }

    /// The listed habits of the day of `now`, in the order of the snapshot; nil when it does not know that day.
    public func habitRows(at now: Date, calendar: Calendar) -> [HabitRow]? {
        let today = Self.day(now, calendar: calendar)
        guard today >= written, today <= through else { return nil }
        return (habits ?? []).compactMap { habit in
            guard let day = habit.days[today], Self.isListed(day) else { return nil }
            return HabitRow(habit: habit, day: day)
        }
    }

    /// The record of a tap on the box of the habit at `path` with the stable ID `note`, as the widget showed it: it
    /// checks the day of the tap. Nil when the snapshot is of another vault, has no such habit or day (another one
    /// may stand at the path by now), or the day is checked already.
    public func habitCheck(
        of path: String, note: String?, vault shown: UUID, now: Date, calendar: Calendar
    ) -> TaskCheck? {
        let today = Self.day(now, calendar: calendar)
        guard shown == vaultID, let habit = habits?.first(where: { $0.path == path && $0.note == note }),
            let day = habit.days[today], !day.isChecked
        else { return nil }
        return TaskCheck(
            vaultID: vaultID, path: habit.path, note: habit.note, line: 0, source: "", tapped: now, day: today)
    }

    /// The habits whose check of `day` waits for the app.
    public func waitingHabits(_ checks: [TaskCheck], on day: String) -> Set<String> {
        let waiting = (habits ?? []).filter { habit in
            checks.contains {
                $0.vaultID == vaultID && $0.day == day && $0.path == habit.path && $0.note == habit.note
            }
        }
        return Set(waiting.map(\.path))
    }
}
