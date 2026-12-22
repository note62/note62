import Foundation

// iCal export of tasks (docs/13, "iCal export úkolů"): a pure function from tasks and a configuration to the
// bytes of one `.ics` file. No server, no clock: everything that could vary comes in as an argument.

/// A task and its stable identity. The identity comes from the index (docs/07, "Identita úkolu"); the generator
/// only turns it into a `UID`.
public struct ICalTask: Sendable, Hashable {
    /// Identity of the task, unique within one feed. Becomes the `UID` together with `ICalConfiguration.uidDomain`.
    public var id: String
    /// The stable ID of the note (its `id` key, docs/02): the link of the task names the note by it. Nil for a note
    /// without one: the task is written without a link (#1030).
    public var noteID: String?
    public var entry: TaskEntry

    public init(id: String, noteID: String? = nil, entry: TaskEntry) {
        self.id = id
        self.noteID = noteID
        self.entry = entry
    }
}

/// What a task becomes in the calendar.
public enum ICalVariant: Sendable, Hashable {
    /// `VEVENT` (default): shown by Apple and Google Calendar.
    case event
    /// `VTODO` (`tasks-vtodo.ics`): for clients that show to-dos (Thunderbird, DAVx5 + Tasks.org).
    case todo
}

/// One channel of the feed: its filter and how tasks are written.
public struct ICalConfiguration: Sendable, Hashable {
    /// `X-WR-CALNAME`.
    public var calendarName: String
    /// `vaultID` of the vault in `note62://open?vault=…`, the link of every task.
    public var vaultID: UUID
    /// Time zone of due times and of "today" (`Europe/Prague`). UTC is written with `Z` and without `VTIMEZONE`.
    public var timeZone: TimeZone
    public var variant: ICalVariant
    /// Only notes in this folder (vault-relative, subfolders included; same rules as `TaskQuery.folder`).
    public var folder: String?
    /// Only tasks with this tag (with or without `#`; same rules as `TaskQuery.tag`).
    public var tag: String?
    /// Only tasks with at least one of these tags (OR), together with `tag`; same matching as `tag`. Empty: no filter.
    public var tags: [String]
    /// Tasks with any of these tags are left out; wins over `tag` and `tags`.
    public var excludeTags: [String]
    /// Length of an event with a time, in minutes (1...1440). Not used for all-day events and `VTODO`.
    public var eventMinutes: Int
    /// Reminder before a task with a time, in minutes; nil for none. A task without a time gets no reminder.
    public var alarmMinutesBefore: Int?
    /// Keep done tasks whose `done:` date lies in the last N days, today included; nil leaves done tasks out.
    /// A done task without a `done:` date is always left out (its age is unknown).
    public var includeCompletedDays: Int?
    /// Write every task as an all-day item on its due date, also a task with a time (no time, no reminder).
    public var allDay: Bool
    /// The `UID` is `<id>@<uidDomain>`.
    public var uidDomain: String

    public init(
        calendarName: String = "Note62", vaultID: UUID, timeZone: TimeZone, variant: ICalVariant = .event,
        folder: String? = nil, tag: String? = nil, eventMinutes: Int = 15, alarmMinutesBefore: Int? = nil,
        includeCompletedDays: Int? = nil, allDay: Bool = false, tags: [String] = [], excludeTags: [String] = [],
        uidDomain: String = "note62d"
    ) {
        self.vaultID = vaultID
        self.calendarName = calendarName
        self.timeZone = timeZone
        self.variant = variant
        self.folder = folder
        self.tag = tag
        self.eventMinutes = eventMinutes
        self.alarmMinutesBefore = alarmMinutesBefore
        self.includeCompletedDays = includeCompletedDays
        self.allDay = allDay
        self.tags = tags
        self.excludeTags = excludeTags
        self.uidDomain = uidDomain
    }
}

public enum ICalExport {
    /// The calendar as UTF-8 bytes. Same arguments give the same bytes.
    public static func data(_ tasks: [ICalTask], configuration: ICalConfiguration, generatedAt: Date) -> Data {
        Data(generate(tasks, configuration: configuration, generatedAt: generatedAt).utf8)
    }

    /// The calendar as text with CRLF line ends.
    ///
    /// - Included: open and in-progress tasks with a due date; done tasks with a due date when
    ///   `includeCompletedDays` keeps them. Tasks without a due date and cancelled tasks are left out.
    /// - A recurring task is its own nearest occurrence: the next one is created when this one is completed
    ///   (docs/07), so there is never an `RRULE`. The completed occurrence keeps its identity and the new one has
    ///   another, so the two are two items in the calendar.
    /// - Order: by due date and time, then identity; a repeated identity is written once. The order of
    ///   `tasks` does not matter.
    /// - `generatedAt` is the `DTSTAMP` of every item and the instant that "today" for `includeCompletedDays`
    ///   is taken from. To keep the `ETag` stable pass something that changes only with the data (e.g. the time
    ///   of the last index change), not the current time.
    public static func generate(_ tasks: [ICalTask], configuration: ICalConfiguration, generatedAt: Date) -> String {
        let today = TaskDate(generatedAt, in: configuration.timeZone)
        let selected = select(tasks, configuration: configuration, today: today)
        let stamp = ICalFormat.dateTime(unix: Int(generatedAt.timeIntervalSince1970.rounded(.down))) + "Z"
        let utc = ICalTimeZone.isUTC(configuration.timeZone)

        var writer = ICalWriter()
        writer.begin("VCALENDAR")
        writer.add("VERSION", "2.0")
        writer.add("PRODID", "-//Note62//TasksKit iCal//EN")
        writer.add("CALSCALE", "GREGORIAN")
        writer.add("X-WR-CALNAME", ICalWriter.escapeText(configuration.calendarName))
        writer.add("X-WR-TIMEZONE", ICalWriter.escapeText(utc ? "UTC" : configuration.timeZone.identifier))
        let dues = configuration.allDay ? [] : selected.compactMap { $0.entry.task.due }
        let timedYears = dues.filter { $0.time != nil }.map { $0.date.year }
        if !utc, let low = timedYears.min(), let high = timedYears.max() {
            ICalTimeZone.write(configuration.timeZone, years: low...high, to: &writer)
        }
        let context = ItemContext(configuration: configuration, stamp: stamp, utc: utc)
        for item in selected { context.write(item, to: &writer) }
        writer.end("VCALENDAR")
        return writer.render()
    }

    // MARK: Selection

    private static func select(_ tasks: [ICalTask], configuration: ICalConfiguration, today: TaskDate?) -> [ICalTask] {
        let folderPrefix = configuration.folder.flatMap(normalizedFolder).map { $0 + "/" }
        let wanted = Set(
            ([configuration.tag].compactMap { $0 } + configuration.tags).compactMap(normalizedTag).map(TagKey.of))
        let unwanted = Set(configuration.excludeTags.compactMap(normalizedTag).map(TagKey.of))
        var doneStart: TaskDate?
        if let days = configuration.includeCompletedDays, days >= 1, let today {
            doneStart = today.adding(days: 1 - days) ?? TaskDate.earliest
        }
        let kept = tasks.filter { item in
            let task = item.entry.task
            guard task.due != nil else { return false }
            switch task.state {
            case .open, .inProgress, .postponed: break
            case .done:
                guard let doneStart, let completed = task.completedOn, completed >= doneStart else { return false }
            case .cancelled: return false
            }
            if let folderPrefix, !item.entry.notePath.precomposedStringWithCanonicalMapping.hasPrefix(folderPrefix) {
                return false
            }
            let keys = task.tags.map(TagKey.of)
            if !wanted.isEmpty, !keys.contains(where: wanted.contains) { return false }
            if keys.contains(where: unwanted.contains) { return false }
            return true
        }
        let sorted = kept.sorted(by: order)
        var seen = Set<String>()
        return sorted.filter { seen.insert($0.id).inserted }
    }

    private static func order(_ lhs: ICalTask, _ rhs: ICalTask) -> Bool {
        let (left, right) = (lhs.entry.task, rhs.entry.task)
        if let leftDue = left.due, let rightDue = right.due, leftDue != rightDue { return leftDue < rightDue }
        if lhs.id != rhs.id { return lhs.id.utf8.lexicographicallyPrecedes(rhs.id.utf8) }
        if lhs.entry.notePath != rhs.entry.notePath {
            return lhs.entry.notePath.utf8.lexicographicallyPrecedes(rhs.entry.notePath.utf8)
        }
        return left.lineNumber < right.lineNumber
    }

    private static func normalizedFolder(_ folder: String) -> String? {
        let trimmed = folder.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
        return trimmed.isEmpty ? nil : trimmed.precomposedStringWithCanonicalMapping
    }

    private static func normalizedTag(_ raw: String) -> String? {
        let name = raw.hasPrefix("#") ? String(raw.dropFirst()) : raw
        return name.isEmpty ? nil : name.precomposedStringWithCanonicalMapping
    }
}

/// Writes one task as `VEVENT` or `VTODO`.
private struct ItemContext {
    let configuration: ICalConfiguration
    let stamp: String
    let utc: Bool

    func write(_ item: ICalTask, to writer: inout ICalWriter) {
        let task = item.entry.task
        guard let stored = task.due else { return }
        let due = configuration.allDay ? TaskDue(date: stored.date) : stored
        let isEvent = configuration.variant == .event
        let component = isEvent ? "VEVENT" : "VTODO"
        writer.begin(component)
        writer.add("UID", ICalWriter.escapeText("\(item.id)@\(configuration.uidDomain)"))
        writer.add("DTSTAMP", stamp)
        if isEvent {
            writeEventTimes(due, to: &writer)
        } else {
            writeValue("DUE", due, to: &writer)
        }
        var summary = task.text
        if let priority = task.priority { summary += (summary.isEmpty ? "" : " ") + priority.token }
        if isEvent, task.state == .done { summary = "\u{2713} " + summary }
        writer.add("SUMMARY", ICalWriter.escapeText(summary))
        if let priority = task.priority {
            // RFC 5545: 1 is the highest, 9 the lowest, 5 the middle.
            writer.add("PRIORITY", priority == .high ? "1" : priority == .medium ? "5" : "9")
        }
        if !isEvent {
            writeTodoStatus(task, to: &writer)
        } else if task.state == .postponed {
            // An event has no "needs action"; a postponed one is the closest to "not firm now".
            writer.add("STATUS", "TENTATIVE")
        }
        if !task.tags.isEmpty {
            writer.add("CATEGORIES", task.tags.map { ICalWriter.escapeText($0) }.joined(separator: ","))
        }
        if let link = noteLink(for: item) {
            writer.add("DESCRIPTION", ICalWriter.escapeText(item.entry.notePath + "\n" + link))
            writer.add("URL", link)
        } else {
            writer.add("DESCRIPTION", ICalWriter.escapeText(item.entry.notePath))
        }
        // A postponed task is exported without an alarm: nobody is working on it now.
        if due.time != nil, task.state != .postponed, let minutes = configuration.alarmMinutesBefore {
            writeAlarm(minutes, summary: summary, isEvent: isEvent, to: &writer)
        }
        writer.end(component)
    }

    /// `note62://open?vault=<uuid>&note=<note id>` (docs/10): the vault ID names the vault (#1026: a name differs
    /// between devices) and the stable ID the note, so the link survives a rename or a move (#1030). A note without
    /// an ID has no link: nothing names it by its path.
    private func noteLink(for item: ICalTask) -> String? {
        guard let noteID = item.noteID, !noteID.isEmpty else { return nil }
        let vault = configuration.vaultID.uuidString.lowercased()
        return "note62://open?vault=\(vault)&note=\(ICalWriter.percentEncode(noteID))"
    }

    private func writeEventTimes(_ due: TaskDue, to writer: inout ICalWriter) {
        guard due.time != nil else {
            writer.add("DTSTART", parameters: [("VALUE", "DATE")], ICalFormat.date(due.date))
            if let next = due.date.adding(days: 1) {
                writer.add("DTEND", parameters: [("VALUE", "DATE")], ICalFormat.date(next))
            }
            return
        }
        writeValue("DTSTART", due, to: &writer)
        // `DURATION`, not a `DTEND` computed in wall clock time: the length is elapsed time (RFC 5545, 3.3.5), so
        // an event that spans a daylight saving change keeps its length. A start that does not exist (spring,
        // 02:00-03:00) or exists twice (autumn) is read by the client with the offset before the change, as RFC
        // 5545 says: 02:50 on the spring change day is 03:50 local time, the first 02:30 in autumn is the summer one.
        let minutes = min(max(configuration.eventMinutes, 1), 1440)
        let hours = minutes / 60 > 0 ? "\(minutes / 60)H" : ""
        let rest = minutes % 60 > 0 ? "\(minutes % 60)M" : ""
        writer.add("DURATION", "PT" + hours + rest)
    }

    /// A property with a date or a date-time in the configured zone.
    private func writeValue(_ name: String, _ due: TaskDue, to writer: inout ICalWriter) {
        guard let time = due.time else {
            writer.add(name, parameters: [("VALUE", "DATE")], ICalFormat.date(due.date))
            return
        }
        let text = ICalFormat.dateTime(due.date, time)
        if utc {
            writer.add(name, text + "Z")
        } else {
            writer.add(name, parameters: [("TZID", configuration.timeZone.identifier)], text)
        }
    }

    private func writeTodoStatus(_ task: TaskItem, to writer: inout ICalWriter) {
        switch task.state {
        case .open, .postponed: writer.add("STATUS", "NEEDS-ACTION")
        case .inProgress: writer.add("STATUS", "IN-PROCESS")
        case .done, .cancelled:
            writer.add("STATUS", task.state == .done ? "COMPLETED" : "CANCELLED")
            if task.state == .done, let completed = task.completedOn {
                let unix = ICalTimeZone.utcUnix(localUnix: completed.dayNumber * 86_400, in: configuration.timeZone)
                writer.add("COMPLETED", ICalFormat.dateTime(unix: unix) + "Z")
            }
        }
    }

    private func writeAlarm(_ minutes: Int, summary: String, isEvent: Bool, to writer: inout ICalWriter) {
        writer.begin("VALARM")
        writer.add("ACTION", "DISPLAY")
        writer.add("DESCRIPTION", ICalWriter.escapeText(summary))
        // A to-do has only DUE, so the reminder is relative to the end.
        let parameters = isEvent ? [] : [("RELATED", "END")]
        writer.add("TRIGGER", parameters: parameters, "-PT\(max(minutes, 0))M")
        writer.end("VALARM")
    }
}
