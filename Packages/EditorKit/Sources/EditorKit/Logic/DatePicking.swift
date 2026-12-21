import Foundation
import MarkdownKit
import TasksKit

/// What the date popover edits: the due date of a task, its time and its recurrence (docs/07, "Výběr data a
/// času v editoru"). Always written in the grammar of `TasksKit`.
public struct DatePickerValue: Equatable, Sendable {
    public var date: TaskDate
    public var time: TaskTime?
    public var recurrence: TaskRecurrence?

    public init(date: TaskDate, time: TaskTime? = nil, recurrence: TaskRecurrence? = nil) {
        self.date = date
        self.time = time
        self.recurrence = recurrence
    }

    /// The token as it goes into the text: `@2026-12-11` or `@2026-12-11 09:30`.
    public var dueToken: String { TaskDue(date: date, time: time).description }
}

/// The `@` the caret is in or at, and what the chosen value replaces.
public struct DatePickContext: Equatable, Sendable {
    public enum Origin: Equatable, Sendable {
        /// `@` and the start of a word typed behind it (`@zít`).
        case typing
        /// A complete `@2026-12-11` or `@2026-12-11 09:30` that exists in the text already.
        case existing
        /// The recurrence of a task (`every 2 weeks on mon,thu`) that a click is in: the picker edits it and the due
        /// date of the line.
        case recurrence
    }

    public var origin: Origin
    /// UTF-16 range in the text that the chosen value replaces (`@` included).
    public var range: NSRange
    /// What was typed behind the `@` (empty for an existing date).
    public var query: String
    /// The value to start with: the existing date, else `nil` (today is used).
    public var existing: DatePickerValue?
    /// The recurrence of the task the line is, if any.
    public var recurrence: TaskRecurrence?
    /// Whether the line is a task, so a recurrence can be set.
    public var allowsRecurrence: Bool
}

/// The quick choices of the popover (docs/07).
public enum DateQuickChoice: CaseIterable, Sendable {
    case today
    case tomorrow
    case inAWeek
    case nextMonday
    case noTime
    case cancel

    /// The value after the choice; `nil` for `cancel`. The choices of a day replace the date and keep the time
    /// and the recurrence, "no time" removes the time.
    public func apply(to value: DatePickerValue, today: TaskDate) -> DatePickerValue? {
        var result = value
        switch self {
        case .today: result.date = today
        case .tomorrow: result.date = today.adding(days: 1) ?? today
        case .inAWeek: result.date = today.adding(days: 7) ?? today
        case .nextMonday: result.date = DatePicking.next(.mon, after: today)
        case .noTime: result.time = nil
        case .cancel: return nil
        }
        return result
    }

    /// Whether the choice picks a day (and so inserts it at once) rather than adjusting the value.
    public var picksDay: Bool {
        switch self {
        case .today, .tomorrow, .inAWeek, .nextMonday: true
        case .noTime, .cancel: false
        }
    }
}

public enum DatePicking {
    // MARK: Words

    /// Czech and English names of the days, without diacritics and in lower case.
    private static let weekdayNames: [String: TaskWeekday] = [
        "po": .mon, "pondeli": .mon, "mon": .mon, "monday": .mon,
        "ut": .tue, "utery": .tue, "tue": .tue, "tuesday": .tue,
        "st": .wed, "streda": .wed, "wed": .wed, "wednesday": .wed,
        "ct": .thu, "ctvrtek": .thu, "thu": .thu, "thursday": .thu,
        "pa": .fri, "patek": .fri, "fri": .fri, "friday": .fri,
        "so": .sat, "sobota": .sat, "sat": .sat, "saturday": .sat,
        "ne": .sun, "nedele": .sun, "sun": .sun, "sunday": .sun,
    ]
    /// Offsets in days from today.
    private static let dayNames: [String: Int] = [
        "dnes": 0, "today": 0, "zitra": 1, "tomorrow": 1, "pozitri": 2,
    ]

    static func fold(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    /// The first `weekday` after `date` (never `date` itself).
    public static func next(_ weekday: TaskWeekday, after date: TaskDate) -> TaskDate {
        for offset in 1...7 {
            if let day = date.adding(days: offset), day.weekday == weekday { return day }
        }
        return date
    }

    /// The date a word stands for (`zítra`, `po`, `tomorrow`, `friday`, `2026-12-24`), `nil` when it is none.
    /// A day of the week is the next one after today.
    public static func resolve(_ query: String, today: TaskDate) -> TaskDate? {
        let word = fold(query.trimmingCharacters(in: .whitespaces))
        guard !word.isEmpty else { return nil }
        if let offset = dayNames[word] { return today.adding(days: offset) }
        if let weekday = weekdayNames[word] { return next(weekday, after: today) }
        return TaskDate(word)
    }

    /// Whether `query` is, or can still become, something `resolve(_:today:)` understands. A word that cannot
    /// (`@petrovi`) is plain text and gets no popover.
    public static func isPlausible(_ query: String) -> Bool {
        let word = fold(query)
        if word.isEmpty { return true }
        if word.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "-") }) {
            return word.count <= 10 && word.first?.isNumber == true
        }
        let names = Set(weekdayNames.keys).union(dayNames.keys)
        return names.contains { $0.hasPrefix(word) }
    }

    /// `9`, `09`, `9:30`, `09:30` and `0930` as a time.
    public static func parseTime(_ text: String) -> TaskTime? {
        let body = text.trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty, body.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ":") }) else { return nil }
        if let colon = body.firstIndex(of: ":") {
            let hour = body[..<colon]
            let minute = body[body.index(after: colon)...]
            guard (1...2).contains(hour.count), minute.count == 2, let hours = Int(hour), let minutes = Int(minute)
            else { return nil }
            return TaskTime(hour: hours, minute: minutes)
        }
        switch body.count {
        case 1, 2: return Int(body).flatMap { TaskTime(hour: $0, minute: 0) }
        case 4: return TaskTime(hour: Int(body.prefix(2)) ?? -1, minute: Int(body.suffix(2)) ?? -1)
        default: return nil
        }
    }

    // MARK: Context

    private static func isQueryCharacter(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar) || scalar == "-"
    }

    /// Whether `index` lies in a `%% comment %%` or in a display math block, which may have been opened on a line
    /// above (a line alone cannot tell). Only a text with a `%%` or `$$` in it is tokenized as a whole.
    private static func isInMultilineBlock(in text: NSString, at index: Int) -> Bool {
        guard text.range(of: "%%").location != NSNotFound || text.range(of: "$$").location != NSNotFound else {
            return false
        }
        return MarkdownTokenizer(text as String).tokens.contains { token in
            switch token.kind {
            case .comment, .mathBlock: token.range.contains(index)
            default: false
            }
        }
    }

    /// Whether `index` lies in a comment, inline code, a link, a wikilink, an embed, a URL or math of its line.
    /// There a `@`, `#` or `every` is literal text, so nothing is suggested.
    static func isLiteral(in text: NSString, at index: Int) -> Bool {
        let parts = text.lineParts(at: index)
        guard index >= parts.content.location, index < NSMaxRange(parts.content) else { return false }
        if isInMultilineBlock(in: text, at: index) { return true }
        let line = text.substring(with: parts.content)
        let skip = ListLine.parse(line)?.markerStart ?? line.prefix { $0 == " " || $0 == "\t" }.utf16.count
        let local = index - parts.content.location - skip
        guard local >= 0 else { return false }
        return MarkdownTokenizer((line as NSString).substring(from: skip)).tokens.contains { token in
            switch token.kind {
            case .inlineCode, .wikilink, .embed, .link, .image, .url, .math, .linkReference, .imageReference,
                .footnoteReference, .linkDefinition, .linkTarget:
                token.range.contains(local)
            default: false
            }
        }
    }

    /// The popover to show after an edit: the `@` the caret is right behind, with a word typed after it that
    /// can still become a date. Nothing for text that is not a date (`@petrovi`, an e-mail address).
    public static func typingContext(in text: NSString, caret: Int) -> DatePickContext? {
        guard caret >= 0, caret <= text.length else { return nil }
        let parts = text.lineParts(at: caret)
        guard caret >= parts.content.location, caret <= NSMaxRange(parts.content) else { return nil }
        var start = caret
        while start > parts.content.location, isQueryCharacter(text.character(at: start - 1)) { start -= 1 }
        guard start > parts.content.location, text.character(at: start - 1) == 0x40 else { return nil }  // "@"
        let at = start - 1
        guard !isLiteral(in: text, at: at) else { return nil }
        if at > parts.content.location {
            // The parser takes `@date` only after a space or a tab (docs/07), so the popover is offered only there.
            guard TriggerBoundary.allows(after: text.character(at: at - 1)) else { return nil }
        }
        // The word goes on behind the caret: the caret is in the middle of it, which the popover leaves alone.
        if caret < NSMaxRange(parts.content), isQueryCharacter(text.character(at: caret)) { return nil }
        let query = text.substring(with: NSRange(location: start, length: caret - start))
        guard isPlausible(query), TaskDate(query) == nil else { return nil }
        let task = TaskItem.parse(line: text.substring(with: parts.content))
        return DatePickContext(
            origin: .typing, range: NSRange(location: at, length: caret - at), query: query, existing: nil,
            recurrence: task?.recurrence, allowsRecurrence: task != nil)
    }

    /// The complete date `@2026-12-11 [09:30]` that the caret is in or at the end of (a click on its chip).
    public static func existingContext(in text: NSString, at index: Int) -> DatePickContext? {
        guard index >= 0, index <= text.length else { return nil }
        let parts = text.lineParts(at: index)
        guard index >= parts.content.location, index <= NSMaxRange(parts.content) else { return nil }
        // A date inside a multiline comment or math block is plain text, like for the typing context.
        guard !isInMultilineBlock(in: text, at: index) else { return nil }
        let line = text.substring(with: parts.content)
        let local = index - parts.content.location
        // A line alone that is indented would be taken for code: the item is tokenized from its marker on.
        let skip = ListLine.parse(line)?.markerStart ?? line.prefix { $0 == " " || $0 == "\t" }.utf16.count
        let body = (line as NSString).substring(from: skip)
        guard
            let token = MarkdownTokenizer(body).tokens.first(where: { token in
                guard case .date = token.kind else { return false }
                return local >= token.range.lowerBound + skip && local <= token.range.upperBound + skip
            })
        else { return nil }
        let range = NSRange(location: token.range.lowerBound + skip, length: token.range.count)
        guard let value = parseToken((line as NSString).substring(with: range)) else { return nil }
        let task = TaskItem.parse(line: line)
        return DatePickContext(
            origin: .existing, range: NSRange(location: range.location + parts.content.location, length: range.length),
            query: "",
            existing: DatePickerValue(date: value.date, time: value.time, recurrence: task?.recurrence),
            recurrence: task?.recurrence, allowsRecurrence: task != nil)
    }

    /// The recurrence token of the task line that `index` is in or at the end of (a click on `every week`). The
    /// range of the context is the token; the start value is the due date of the task, if it has one.
    public static func recurrenceContext(in text: NSString, at index: Int) -> DatePickContext? {
        guard index >= 0, index <= text.length else { return nil }
        let parts = text.lineParts(at: index)
        guard index >= parts.content.location, index <= NSMaxRange(parts.content),
            !isInMultilineBlock(in: text, at: index)
        else { return nil }
        let line = text.substring(with: parts.content)
        guard line.range(of: "every", options: .caseInsensitive) != nil,
            let task = documentTask(in: text, lineStart: parts.content.location, line: line),
            let recurrence = task.recurrence, let local = task.recurrenceSourceRange
        else { return nil }
        let range = NSRange(location: local.location + parts.content.location, length: local.length)
        guard index >= range.location, index <= NSMaxRange(range) else { return nil }
        let existing = task.due.map { DatePickerValue(date: $0.date, time: $0.time, recurrence: recurrence) }
        return DatePickContext(
            origin: .recurrence, range: range, query: "", existing: existing, recurrence: recurrence,
            allowsRecurrence: true)
    }

    /// The task on the line `line` that starts at `lineStart`, read with the whole note (`TaskItem.parseAll`): the
    /// reference labels defined elsewhere and comments opened above decide what is a token (`[every week][ref]` is
    /// link text). Nil when the line is not a task.
    static func documentTask(in text: NSString, lineStart: Int, line: String) -> TaskItem? {
        // The line number as `TaskItem.parseAll` counts it: `\n`, `\r\n` and `\r` end a line.
        var number = 0
        var afterReturn = false
        for unit in text.substring(to: lineStart).utf16 {
            if unit == 0x0A {
                if !afterReturn { number += 1 }
                afterReturn = false
            } else {
                if unit == 0x0D { number += 1 }
                afterReturn = unit == 0x0D
            }
        }
        guard let item = TaskItem.parseAll(in: text as String).first(where: { $0.lineNumber == number }),
            item.source == line
        else { return nil }
        return item
    }

    /// The popover for the caret: the typing context, else the existing date, else the recurrence of a task.
    public static func context(in text: NSString, caret: Int) -> DatePickContext? {
        typingContext(in: text, caret: caret) ?? existingContext(in: text, at: caret)
            ?? recurrenceContext(in: text, at: caret)
    }

    /// `@2026-12-11` or `@2026-12-11 9:30` as a date and a time.
    static func parseToken(_ token: String) -> (date: TaskDate, time: TaskTime?)? {
        guard token.hasPrefix("@") else { return nil }
        let parts = token.dropFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard let day = parts.first, parts.count <= 2, let date = TaskDate(String(day)) else { return nil }
        if parts.count == 2 {
            guard let time = parseTime(String(parts[1])) else { return nil }
            return (date, time)
        }
        return (date, nil)
    }

    // MARK: Edit

    /// The value the popover starts with for `context`: the existing date, the date a typed word stands for,
    /// else today.
    public static func startValue(for context: DatePickContext, today: TaskDate) -> DatePickerValue {
        if let existing = context.existing { return existing }
        let date = resolve(context.query, today: today) ?? today
        return DatePickerValue(date: date, time: nil, recurrence: context.recurrence)
    }

    /// The one edit that puts `value` into the text: the `@…` of the context is replaced by the token, a
    /// recurrence is set, changed or removed on the same task line, the caret goes behind the date. `nil` when
    /// nothing would change.
    ///
    /// For the context of a recurrence, the token is replaced or removed through `TaskItem.setRecurrence` (never a
    /// second one) and the due date of the line is set through `setDue`; a task without a due date gets one only
    /// when another day than `today`, or a time, was chosen. The caret goes behind the recurrence.
    public static func edit(
        applying value: DatePickerValue, in context: DatePickContext, text: NSString, today: TaskDate? = nil
    ) -> TextEdit? {
        guard NSMaxRange(context.range) <= text.length else { return nil }
        let parts = text.lineParts(at: context.range.location)
        guard NSMaxRange(context.range) <= NSMaxRange(parts.content) else { return nil }
        let lineStart = parts.content.location
        let line = text.substring(with: parts.content)
        let local = NSRange(location: context.range.location - lineStart, length: context.range.length)
        if context.origin == .recurrence {
            return recurrenceEdit(applying: value, in: text, line: parts.content, at: local.location, today: today)
        }
        let token = value.dueToken
        var updated = (line as NSString).replacingCharacters(in: local, with: token)
        var caret = local.location + (token as NSString).length
        if context.allowsRecurrence, var item = TaskItem.parse(line: updated), item.recurrence != value.recurrence {
            item.setRecurrence(value.recurrence)
            let moved = TextEdit.replacing(updated, with: item.source, selection: NSRange(location: 0, length: 0))
            caret = moved.map(caret)
            updated = item.source
        }
        guard updated != line else { return nil }
        var edit = TextEdit.replacing(line, with: updated, selection: NSRange(location: lineStart + caret, length: 0))
        edit.range.location += lineStart
        return edit
    }

    private static func recurrenceEdit(
        applying value: DatePickerValue, in text: NSString, line lineRange: NSRange, at offset: Int, today: TaskDate?
    ) -> TextEdit? {
        let lineStart = lineRange.location
        let line = text.substring(with: lineRange)
        guard var item = documentTask(in: text, lineStart: lineStart, line: line), item.recurrenceSourceRange != nil
        else { return nil }
        if item.due != nil || today == nil || value.date != today || value.time != nil {
            item.setDue(TaskDue(date: value.date, time: value.time))
        }
        item.setRecurrence(value.recurrence)
        let updated = item.source
        guard updated != line else { return nil }
        let caret = item.recurrenceSourceRange.map(NSMaxRange) ?? min(offset, (updated as NSString).length)
        var edit = TextEdit.replacing(line, with: updated, selection: NSRange(location: lineStart + caret, length: 0))
        edit.range.location += lineStart
        return edit
    }
}
