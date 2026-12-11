import Foundation
import TasksKit

/// What "today" is for a view and in which time zone instants (the modification time) fall on a day.
public struct ViewContext: Sendable, Hashable {
    public let today: TaskDate
    public let timeZone: TimeZone

    public init(today: TaskDate, timeZone: TimeZone = .current) {
        self.today = today
        self.timeZone = timeZone
    }

    /// The calendar day of `now` in `timeZone`; nil only for an instant outside the years 1...9999.
    public init?(now: Date, timeZone: TimeZone = .current) {
        guard let today = TaskDate(now, in: timeZone) else { return nil }
        self.init(today: today, timeZone: timeZone)
    }

    var taskContext: TaskViewContext { TaskViewContext(today: today) }
}

extension ViewFilter {
    /// Whether a value passes the condition (docs/18). Texts are compared in NFC without regard to case. An empty
    /// value is equal to nothing but an empty text, is not less or greater than anything and is not equal-not
    /// (`status != done` holds for a note without `status`). A list holds when one of its elements does (`!=`: when
    /// none equals). A value that cannot be read as the type of the value compared with does not match.
    func matches(_ value: ViewValue, context: ViewContext) -> Bool {
        switch condition {
        case .isEmpty: return value.isEmpty
        case .isNotEmpty: return !value.isEmpty
        case .notEquals(let raw): return !Self.equals(value, raw, context)
        case .equals, .less, .lessOrEqual, .greater, .greaterOrEqual:
            if case .list(let items) = value { return items.contains { matches($0, context: context) } }
            return matchesScalar(value, context: context)
        case .contains(let raw): return Self.contains(value, raw)
        case .withinLastDays(let days):
            guard case .date(let date) = value else { return false }
            // A start before the first day that exists: every day up to today.
            let start = context.today.adding(days: 1 - days)
            return (start.map { date.day >= $0 } ?? true) && date.day <= context.today
        }
    }

    private func matchesScalar(_ value: ViewValue, context: ViewContext) -> Bool {
        switch condition {
        case .equals(let raw): return Self.equals(value, raw, context)
        case .less(let raw): return Self.compare(value, raw, context).map { $0 < 0 } ?? false
        case .lessOrEqual(let raw): return Self.compare(value, raw, context).map { $0 <= 0 } ?? false
        case .greater(let raw): return Self.compare(value, raw, context).map { $0 > 0 } ?? false
        case .greaterOrEqual(let raw): return Self.compare(value, raw, context).map { $0 >= 0 } ?? false
        default: return false
        }
    }

    private static func fold(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func date(_ raw: String, _ context: ViewContext) -> ViewDate? {
        switch fold(raw.trimmingCharacters(in: .whitespaces)) {
        case "today", "dnes": return ViewDate(day: context.today)
        default: return ViewDate.parse(raw.trimmingCharacters(in: .whitespaces))
        }
    }

    private static func equals(_ value: ViewValue, _ raw: String, _ context: ViewContext) -> Bool {
        switch value {
        case .empty: return raw.trimmingCharacters(in: .whitespaces).isEmpty
        case .text(let text):
            return fold(text.trimmingCharacters(in: .whitespaces)) == fold(raw.trimmingCharacters(in: .whitespaces))
        case .link(let target):
            return fold(target) == fold(raw.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")))
        case .number(let number): return ViewValue.parseNumber(raw).map { $0 == number } ?? false
        case .bool(let flag): return ViewValue.parse(raw, as: .bool).map { $0 == .bool(flag) } ?? false
        case .date(let stored):
            guard let wanted = date(raw, context) else { return false }
            // A date without a time matches every time of the day.
            return wanted.secondOfDay == nil ? stored.day == wanted.day : stored == wanted
        case .list(let items):
            if items.isEmpty { return raw.trimmingCharacters(in: .whitespaces).isEmpty }
            return items.contains { equals($0, raw, context) }
        }
    }

    /// -1, 0 or 1; nil when the two cannot be compared.
    private static func compare(_ value: ViewValue, _ raw: String, _ context: ViewContext) -> Int? {
        switch value {
        case .empty, .bool, .link: return nil
        case .number(let number):
            guard let wanted = ViewValue.parseNumber(raw) else { return nil }
            return number < wanted ? -1 : (number > wanted ? 1 : 0)
        case .date(let stored):
            guard let wanted = date(raw, context) else { return nil }
            if wanted.secondOfDay == nil {
                return stored.day < wanted.day ? -1 : (stored.day > wanted.day ? 1 : 0)
            }
            return stored < wanted ? -1 : (stored > wanted ? 1 : 0)
        case .text(let text):
            if text.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
            // Equal without regard to case is equal here (the scalar tie-breaker of the sort order would make
            // `status = done` and `status < done` both true for `DONE`).
            let (a, b) = (fold(text), fold(raw))
            return a == b ? 0 : ViewValue.compareText(a, b)
        case .list: return nil
        }
    }

    private static func contains(_ value: ViewValue, _ raw: String) -> Bool {
        let needle = fold(raw)
        switch value {
        case .empty: return false
        case .list(let items): return items.contains { contains($0, raw) }
        default: return fold(value.displayText).contains(needle)
        }
    }
}

extension Collection<ViewFilter> {
    func allMatch(context: ViewContext, value: (String) -> ViewValue) -> Bool {
        allSatisfy { $0.matches(value($0.field), context: context) }
    }
}

// MARK: Order

enum ViewOrdering {
    /// Sorts `items` by the keys, stably: items equal in all keys keep their order. An empty value is last,
    /// whichever the direction.
    static func sorted<T>(_ items: [T], by sort: [ViewSort], value: (T, String) -> ViewValue) -> [T] {
        guard !sort.isEmpty, items.count > 1 else { return items }
        let keys = items.map { item in sort.map { value(item, $0.column) } }
        let order = items.indices.sorted { lhs, rhs in
            for (position, key) in sort.enumerated() {
                let a = keys[lhs][position]
                let b = keys[rhs][position]
                let result = compare(a, b, descending: key.direction == .descending)
                if result != 0 { return result < 0 }
            }
            return lhs < rhs
        }
        return order.map { items[$0] }
    }

    static func compare(_ a: ViewValue, _ b: ViewValue, descending: Bool) -> Int {
        switch (a.isEmpty, b.isEmpty) {
        case (true, true): return 0
        case (true, false): return 1
        case (false, true): return -1
        default:
            let result = ViewValue.order(a, b)
            return descending ? -result : result
        }
    }
}
