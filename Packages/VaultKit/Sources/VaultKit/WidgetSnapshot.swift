import Foundation

/// What the widget Today shows (docs/10): the app writes it into the shared container, the widget only reads it and
/// never sees the vault or the index. It holds the overdue tasks, those of today and of the next days, so that "today"
/// and "overdue" change over midnight without the app.
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    /// One open or started task.
    public struct Item: Codable, Equatable, Sendable {
        public var id: String
        public var text: String
        /// `yyyy-MM-dd`, so that days compare as text.
        public var day: String
        /// `HH:mm`, nil for a task of the whole day.
        public var time: String?
        /// `!`, `!!` or `!!!`.
        public var priority: String?
        public var isInProgress: Bool
        /// `note62://open?…` of the note, nil for a note without a stable ID.
        public var link: String?
        /// Path of the note in the vault and its stable ID: what a note that gets locked takes out of the widget,
        /// under any name.
        public var path: String
        public var note: String?
        /// The 0-based line of the task and the line itself, for a check from the widget. An empty line: the task
        /// cannot be checked there.
        public var line: Int
        public var source: String

        public init(
            id: String, text: String, day: String, time: String? = nil, priority: String? = nil,
            isInProgress: Bool = false, link: String? = nil, path: String, note: String? = nil,
            line: Int = 0, source: String = ""
        ) {
            self.id = id
            self.text = text
            self.day = day
            self.time = time
            self.priority = priority
            self.isInProgress = isInProgress
            self.link = link
            self.path = path
            self.note = note
            self.line = line
            self.source = source
        }

        /// A file written before there were checks has no line: it still reads, and nothing can be checked in it.
        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(
                id: values.decode(String.self, forKey: .id), text: values.decode(String.self, forKey: .text),
                day: values.decode(String.self, forKey: .day),
                time: values.decodeIfPresent(String.self, forKey: .time),
                priority: values.decodeIfPresent(String.self, forKey: .priority),
                isInProgress: values.decode(Bool.self, forKey: .isInProgress),
                link: values.decodeIfPresent(String.self, forKey: .link),
                path: values.decode(String.self, forKey: .path),
                note: values.decodeIfPresent(String.self, forKey: .note),
                line: values.decodeIfPresent(Int.self, forKey: .line) ?? 0,
                source: values.decodeIfPresent(String.self, forKey: .source) ?? "")
        }
    }

    /// The counted tasks of one note that are not listed, by day (``earlierKey`` for the ones before ``written``).
    public struct Unlisted: Codable, Equatable, Sendable {
        public var path: String
        public var note: String?
        public var days: [String: Int]

        public init(path: String, note: String? = nil, days: [String: Int]) {
            self.path = path
            self.note = note
            self.days = days
        }
    }

    /// The colors of the theme of one appearance, `#RRGGBB`.
    public struct Colors: Codable, Equatable, Sendable {
        public var background: String
        public var text: String
        public var muted: String
        public var faint: String
        public var accent: String
        public var overdue: String
        public var priority: String
        /// The fills of the marks of the habits; nil in a file written before there were habits.
        public var success: String?
        public var warning: String?
        /// The pair of an overdue date; nil when the theme sets none (the date is written in `overdue`).
        public var overdueChip: Chip?
        /// The lines of the icons (`thin`, `bold`); nil for the standard ones.
        public var iconLines: String?

        /// A fill and the label that reads on it.
        public struct Chip: Codable, Equatable, Sendable {
            public var fill: String
            public var label: String

            public init(fill: String, label: String) {
                self.fill = fill
                self.label = label
            }
        }

        public init(
            background: String, text: String, muted: String, faint: String, accent: String, overdue: String,
            priority: String, success: String? = nil, warning: String? = nil, overdueChip: Chip? = nil,
            iconLines: String? = nil
        ) {
            self.background = background
            self.text = text
            self.muted = muted
            self.faint = faint
            self.accent = accent
            self.overdue = overdue
            self.priority = priority
            self.success = success
            self.warning = warning
            self.overdueChip = overdueChip
            self.iconLines = iconLines
        }
    }

    /// The kind of the widget Today, for the reload of its timeline.
    public static let todayKind = "today"
    /// The small widget of the quick buttons; it takes only the colors.
    public static let quickKind = "quick"
    public static let habitsKind = "habits"
    /// The most habits a snapshot holds.
    public static let habitLimit = 20
    /// The most tasks a snapshot lists; the others are only counted.
    public static let itemLimit = 50
    /// How many days after the day of writing the snapshot knows the tasks of.
    public static let daysAhead = 7
    public static let earlierKey = ""

    public var vaultID: UUID
    /// The day the snapshot was written, and the last day it can answer for.
    public var written: String
    public var through: String
    public var items: [Item]
    /// The tasks due before ``written``, and the tasks of each day from then on: the number stays right for the
    /// tasks that are not listed.
    public var earlier: Int
    public var days: [String: Int]
    /// A note that gets locked takes these out of the numbers, too.
    public var unlisted: [Unlisted]
    public var light: Colors
    public var dark: Colors
    public var habits: [Habit]?

    public init(
        vaultID: UUID, written: String, through: String, items: [Item], earlier: Int, days: [String: Int],
        unlisted: [Unlisted] = [], light: Colors, dark: Colors, habits: [Habit]? = nil
    ) {
        self.vaultID = vaultID
        self.written = written
        self.through = through
        self.items = items
        self.earlier = earlier
        self.days = days
        self.unlisted = unlisted
        self.light = light
        self.dark = dark
        self.habits = habits
    }
}

/// What the widget draws at one moment.
public struct WidgetToday: Equatable, Sendable {
    public struct Row: Equatable, Sendable, Identifiable {
        public var item: WidgetSnapshot.Item
        public var isOverdue: Bool
        public var id: String { item.id }
    }

    /// The listed tasks that are due by now, overdue first.
    public var rows: [Row]
    /// All tasks due by now, listed or not.
    public var total: Int
    /// The snapshot does not reach this day: the app has to be opened.
    public var isOutdated: Bool
}

extension WidgetSnapshot {
    /// What is due at `now` in the calendar (and time zone) of the device.
    public func today(at now: Date, calendar: Calendar) -> WidgetToday {
        let day = Self.day(now, calendar: calendar)
        let clock = Self.clock(now, calendar: calendar)
        guard day <= through else { return WidgetToday(rows: [], total: 0, isOutdated: true) }
        let rows = items.filter { $0.day <= day }.map { item in
            let overdue = item.day < day || item.time.map { $0 <= clock } == true
            return WidgetToday.Row(item: item, isOverdue: overdue)
        }
        let total = days.reduce(earlier) { $1.key <= day ? $0 + $1.value : $0 }
        return WidgetToday(
            rows: rows.filter(\.isOverdue) + rows.filter { !$0.isOverdue }, total: total, isOutdated: false)
    }

    /// The moments the widget looks different: `now`, every due time, the clocks going back over a due time and every
    /// midnight up to the one after ``through``. The system wants them some minutes apart, so a moment close to the one
    /// before comes later.
    public func changes(after now: Date, calendar: Calendar) -> [Date] {
        var found = [now]
        var start = calendar.startOfDay(for: now)
        while Self.day(start, calendar: calendar) <= through {
            guard let midnight = calendar.date(byAdding: .day, value: 1, to: start) else { break }
            let day = Self.day(start, calendar: calendar)
            let back = Self.clocksGoingBack(after: start, before: midnight, in: calendar.timeZone)
            var moments: Set<Date> = []
            for time in items.filter({ $0.day == day }).compactMap(\.time) {
                let parts = time.split(separator: ":").compactMap { Int($0) }
                guard parts.count == 2,
                    let due = calendar.nextDate(
                        after: start.addingTimeInterval(-1),
                        matching: DateComponents(hour: parts[0], minute: parts[1]), matchingPolicy: .nextTime,
                        repeatedTimePolicy: .first)
                else { continue }
                moments.insert(due)
                // A time of the repeated hour is ahead again when the clocks go back, and comes a second time.
                if let back, due >= back.moment.addingTimeInterval(-back.by), due < back.moment {
                    moments.formUnion([back.moment, due.addingTimeInterval(back.by)])
                }
            }
            for moment in moments.sorted() where moment > now {
                let spaced = max(moment, found[found.count - 1].addingTimeInterval(5 * 60))
                if spaced < midnight { found.append(spaced) }
            }
            found.append(midnight)
            start = midnight
        }
        return found
    }

    /// The moment between `start` and `end` at which the clocks go back, and by how much.
    private static func clocksGoingBack(
        after start: Date, before end: Date, in zone: TimeZone
    ) -> (moment: Date, by: TimeInterval)? {
        guard let moment = zone.nextDaylightSavingTimeTransition(after: start), moment < end else { return nil }
        let by = zone.secondsFromGMT(for: moment.addingTimeInterval(-1)) - zone.secondsFromGMT(for: moment)
        return by > 0 ? (moment, TimeInterval(by)) : nil
    }

    /// This snapshot without the tasks of the notes at `paths` or with the stable IDs `notes`.
    public func removing(paths: Set<String>, notes: Set<String> = []) -> WidgetSnapshot {
        var copy = self
        func gone(_ path: String, _ note: String?) -> Bool {
            paths.contains(path) || note.map(notes.contains) == true
        }
        func subtract(_ count: Int, on day: String) {
            if day == Self.earlierKey || day < written {
                copy.earlier -= count
            } else {
                copy.days[day, default: count] -= count
            }
        }
        for item in items where gone(item.path, item.note) { subtract(1, on: item.day) }
        for entry in unlisted where gone(entry.path, entry.note) {
            for (day, count) in entry.days { subtract(count, on: day) }
        }
        copy.items.removeAll { gone($0.path, $0.note) }
        copy.unlisted.removeAll { gone($0.path, $0.note) }
        copy.habits?.removeAll { gone($0.path, $0.note) }
        return copy
    }

    /// This snapshot with the tasks of the notes at `paths` only counted, and without their habits: nothing of what the
    /// notes say stays.
    public func unlisting(paths: Set<String>) -> WidgetSnapshot {
        guard !paths.isEmpty else { return self }
        var copy = self
        for item in items where paths.contains(item.path) {
            let key = item.day < written ? Self.earlierKey : item.day
            if let index = copy.unlisted.firstIndex(where: { $0.path == item.path }) {
                copy.unlisted[index].days[key, default: 0] += 1
            } else {
                copy.unlisted.append(Unlisted(path: item.path, note: item.note, days: [key: 1]))
            }
        }
        copy.items.removeAll { paths.contains($0.path) }
        copy.unlisted.sort { $0.path < $1.path }
        copy.habits?.removeAll { paths.contains($0.path) }
        return copy
    }

    /// This snapshot after notes or folders moved inside the vault.
    public func moving(_ moves: [(from: String, to: String)]) -> WidgetSnapshot {
        func moved(_ path: String) -> String {
            for move in moves where VaultPath.isDescendant(path, of: move.from) {
                let rest = VaultPath.components(path).dropFirst(VaultPath.components(move.from).count)
                return rest.reduce(move.to, VaultPath.join)
            }
            return path
        }
        var copy = self
        for index in copy.items.indices { copy.items[index].path = moved(copy.items[index].path) }
        for index in copy.unlisted.indices { copy.unlisted[index].path = moved(copy.unlisted[index].path) }
        copy.habits = copy.habits?.map { habit in
            var habit = habit
            habit.path = moved(habit.path)
            return habit
        }
        return copy
    }

    /// `yyyy-MM-dd` in the Gregorian calendar of the time zone of `calendar`.
    public static func day(_ date: Date, calendar: Calendar) -> String {
        let parts = gregorian(calendar).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private static func clock(_ date: Date, calendar: Calendar) -> String {
        let parts = gregorian(calendar).dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    private static func gregorian(_ calendar: Calendar) -> Calendar {
        var result = Calendar(identifier: .gregorian)
        result.timeZone = calendar.timeZone
        return result
    }
}

// MARK: The file

extension WidgetSnapshot {
    public static let fileName = "widget-today.json"

    /// The snapshot in `folder`, nil when there is none or it cannot be read.
    public static func read(in folder: URL) -> WidgetSnapshot? {
        guard let data = try? Data(contentsOf: folder.appending(path: fileName)) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    /// Writes the snapshot atomically. Unlike ``SharedContainer/write(_:to:)`` the file can be read while the device
    /// is locked (after the first unlock): widgets are drawn then, too.
    public func write(in folder: URL) throws {
        let data = try JSONEncoder().encode(self)
        let url = folder.appending(path: Self.fileName)
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: .atomic)
        #endif
    }

    public static func remove(in folder: URL) {
        try? FileManager.default.removeItem(at: folder.appending(path: fileName))
    }
}
