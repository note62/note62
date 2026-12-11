import Foundation
import MarkdownKit
import TasksKit

/// The type of a value shown in a view (docs/18). A column has one type, inferred from its values or set in the
/// definition (`columns: [price:number]`).
public enum ViewValueType: String, Sendable, Hashable, CaseIterable {
    case text
    case number
    case date
    case bool
    case list
    case link
}

/// A calendar day with an optional time of day, both wall-clock values without a time zone, like the dates of
/// tasks (docs/07). A timestamp of the frontmatter keeps what is written: a zone suffix is ignored.
public struct ViewDate: Sendable, Hashable, Comparable, CustomStringConvertible {
    public var day: TaskDate
    /// Seconds since midnight (0..<86400), nil for a date without a time.
    public var secondOfDay: Int?

    public init(day: TaskDate, secondOfDay: Int? = nil) {
        self.day = day
        self.secondOfDay = secondOfDay.flatMap { (0..<86_400).contains($0) ? $0 : nil }
    }

    /// The day and time of an instant in `timeZone`.
    public init?(_ instant: Date, in timeZone: TimeZone) {
        guard let day = TaskDate(instant, in: timeZone) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute, .second], from: instant)
        self.init(day: day, secondOfDay: (parts.hour ?? 0) * 3600 + (parts.minute ?? 0) * 60 + (parts.second ?? 0))
    }

    /// Orders by day, then by time; a date without a time is before every time of its day.
    public static func < (lhs: ViewDate, rhs: ViewDate) -> Bool {
        if lhs.day != rhs.day { return lhs.day < rhs.day }
        return (lhs.secondOfDay ?? -1) < (rhs.secondOfDay ?? -1)
    }

    /// `YYYY-MM-DD`, or `YYYY-MM-DDTHH:MM:SS` with a time.
    public var description: String {
        guard let seconds = secondOfDay else { return day.description }
        return "\(day)T\(two(seconds / 3600)):\(two(seconds / 60 % 60)):\(two(seconds % 60))"
    }

    private func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }

    /// Parses `YYYY-MM-DD`, optionally followed by `T` or a space and `HH:MM[:SS]` (and a fraction or a zone, which
    /// are ignored). Returns nil for anything else.
    public static func parse(_ text: String) -> ViewDate? {
        let bytes = Array(text.utf8)
        guard bytes.count >= 10, let day = TaskDate(String(String.UnicodeScalarView(text.unicodeScalars.prefix(10))))
        else {
            return nil
        }
        if bytes.count == 10 { return ViewDate(day: day) }
        guard bytes[10] == 0x54 || bytes[10] == 0x74 || bytes[10] == 0x20 else { return nil }
        func digits(_ at: Int) -> Int? {
            guard at + 1 < bytes.count, (0x30...0x39).contains(bytes[at]), (0x30...0x39).contains(bytes[at + 1])
            else { return nil }
            return Int(bytes[at] - 0x30) * 10 + Int(bytes[at + 1] - 0x30)
        }
        guard let hour = digits(11), hour < 24, bytes.count > 13, bytes[13] == 0x3A, let minute = digits(14),
            minute < 60
        else { return nil }
        var second = 0
        var end = 16
        if bytes.count > 16, bytes[16] == 0x3A {
            guard let parsed = digits(17), parsed < 60 else { return nil }
            second = parsed
            end = 19
        }
        let rest = bytes[min(end, bytes.count)...]
        let allowed = Set("0123456789.:+-Zz ".utf8)
        guard rest.allSatisfy({ allowed.contains($0) }) else { return nil }
        return ViewDate(day: day, secondOfDay: hour * 3600 + minute * 60 + second)
    }
}

/// A typed value of a property or a built-in column. Values come from the frontmatter (as the index keeps it),
/// from the index (`title`, `modified`, ...) or from a task.
public indirect enum ViewValue: Sendable, Hashable {
    /// No value: a missing key, `null`, an empty text, or a structure that a view cannot show (a nested map).
    case empty
    case text(String)
    case number(Double)
    case date(ViewDate)
    case bool(Bool)
    case list([ViewValue])
    /// A wikilink `[[Target]]`; the value is the target without the brackets.
    case link(String)

    /// The type of the value; nil for ``empty``. A list has the type ``ViewValueType/list`` whatever it holds.
    public var type: ViewValueType? {
        switch self {
        case .empty: nil
        case .text: .text
        case .number: .number
        case .date: .date
        case .bool: .bool
        case .list: .list
        case .link: .link
        }
    }

    /// True for ``empty``, a blank text and a list without a non-empty element.
    public var isEmpty: Bool {
        switch self {
        case .empty: true
        case .text(let text): text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .list(let items): items.allSatisfy(\.isEmpty)
        default: false
        }
    }

    /// The text of the value as a view shows it: integers without `.0`, dates in ISO form, a list joined by `, `.
    public var displayText: String {
        switch self {
        case .empty: ""
        case .text(let text): text
        case .number(let number): Self.format(number)
        case .date(let date): date.description
        case .bool(let flag): flag ? "true" : "false"
        case .list(let items): items.filter { !$0.isEmpty }.map(\.displayText).joined(separator: ", ")
        case .link(let target): target
        }
    }

    static func format(_ number: Double) -> String {
        if number.isFinite, number == number.rounded(), abs(number) < 1e15 { return String(Int(number)) }
        return String(number)
    }

    /// The number of a value that is one (a numeric text counts, `1,5` too).
    var numericValue: Double? {
        switch self {
        case .number(let number): number
        case .text(let text): Self.parseNumber(text)
        default: nil
        }
    }

    static func parseNumber(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard !trimmed.isEmpty, let number = Double(trimmed), number.isFinite else { return nil }
        // `Double("nan")`, `"0x10"` and `"1e3"` parse, but a view only takes plain decimal numbers.
        guard trimmed.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) || $0 == "." || $0 == "-" || $0 == "+" })
        else { return nil }
        return number
    }

    // MARK: Reading text and data

    /// A text from a note read as a value: a date, a `[[link]]`, else a text; a blank text is empty.
    public static func infer(_ text: String) -> ViewValue {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        if let date = ViewDate.parse(trimmed) { return .date(date) }
        if trimmed.hasPrefix("[["), trimmed.hasSuffix("]]"), trimmed.count > 4 {
            let inner = String(trimmed.dropFirst(2).dropLast(2))
            if !inner.contains("[[") && !inner.contains("]]") {
                // `[[Target|alias]]` and `[[Target#Heading]]` point at the note `Target`.
                let target = inner.split(separator: "|", maxSplits: 1).first.map(String.init) ?? inner
                return .link(target.split(separator: "#", maxSplits: 1).first.map(String.init) ?? target)
            }
        }
        return .text(text)
    }

    /// The value of a frontmatter entry. A nested map is ``empty``.
    public init(_ value: FrontmatterValue) {
        switch value {
        case .null, .map: self = .empty
        case .string(let text): self = Self.infer(text)
        case .integer(let number): self = .number(Double(number))
        case .double(let number): self = number.isFinite ? .number(number) : .text(String(number))
        case .bool(let flag): self = .bool(flag)
        case .date(_, let source): self = ViewDate.parse(source).map(ViewValue.date) ?? .text(source)
        case .list(let items): self = .list(items.map { ViewValue($0) })
        }
    }

    /// The value read back: a text that reads as a date or a link becomes one, as it does from a note.
    var normalized: ViewValue {
        switch self {
        case .text(let text): Self.infer(text)
        case .list(let items): .list(items.map(\.normalized))
        case .number(let number): number.isFinite ? self : .text(String(number))
        default: self
        }
    }

    /// Reads text typed in a cell as a value of `type`. Blank text is ``empty``. Returns nil when the text is not
    /// a value of the type (`abc` as a number).
    public static func parse(_ input: String, as type: ViewValueType) -> ViewValue? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        switch type {
        case .text: return .text(trimmed)
        case .number: return parseNumber(trimmed).map(ViewValue.number)
        case .date: return ViewDate.parse(trimmed).map(ViewValue.date)
        case .bool:
            switch trimmed.lowercased() {
            case "true", "yes", "ano", "1": return .bool(true)
            case "false", "no", "ne", "0": return .bool(false)
            default: return nil
            }
        case .list:
            let items = trimmed.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            return .list(items.map { .text($0) })
        case .link:
            if case .link(let target) = infer(trimmed.hasPrefix("[[") ? trimmed : "[[\(trimmed)]]") {
                return .link(target)
            }
            return nil
        }
    }

    // MARK: Order

    /// Order of two non-empty values: by type first (numbers, dates, text, ...), then by value. Texts compare
    /// without regard to case and diacritics, with numbers in them as numbers (`2` before `10`), and equal texts
    /// by their scalars, so the order is the same on every platform and in every locale.
    static func order(_ lhs: ViewValue, _ rhs: ViewValue) -> Int {
        switch (lhs, rhs) {
        case (.number(let a), .number(let b)): return a < b ? -1 : (a > b ? 1 : 0)
        case (.date(let a), .date(let b)): return a < b ? -1 : (a > b ? 1 : 0)
        case (.bool(let a), .bool(let b)): return a == b ? 0 : (!a ? -1 : 1)
        case (.list(let a), .list(let b)):
            for (x, y) in zip(a, b) {
                // An empty element is after every other one, as an empty value is in a sort: a total order.
                let result: Int
                switch (x.isEmpty, y.isEmpty) {
                case (true, true): result = 0
                case (true, false): result = 1
                case (false, true): result = -1
                default: result = order(x, y)
                }
                if result != 0 { return result }
            }
            return a.count < b.count ? -1 : (a.count > b.count ? 1 : 0)
        default:
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank ? -1 : 1 }
            return compareText(lhs.displayText, rhs.displayText)
        }
    }

    private var rank: Int {
        switch self {
        case .number: 0
        case .date: 1
        case .bool: 2
        case .text, .link: 3
        case .list: 4
        case .empty: 5
        }
    }

    static func compareText(_ lhs: String, _ rhs: String) -> Int {
        let a = lhs.precomposedStringWithCanonicalMapping
        let b = rhs.precomposedStringWithCanonicalMapping
        switch a.compare(b, options: [.caseInsensitive, .diacriticInsensitive, .numeric], range: nil, locale: nil) {
        case .orderedAscending: return -1
        case .orderedDescending: return 1
        case .orderedSame:
            if a == b { return 0 }
            return a.unicodeScalars.lexicographicallyPrecedes(b.unicodeScalars) ? -1 : 1
        }
    }
}

/// The JSON the index keeps for the frontmatter of a note (`IndexedNote.frontmatterJSON`), decoded without
/// losing the difference between `true` and `1`.
enum FrontmatterJSON: Decodable {
    case null
    case bool(Bool)
    case integer(Int)
    case double(Double)
    case string(String)
    case array([FrontmatterJSON])
    case object([String: FrontmatterJSON])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([FrontmatterJSON].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: FrontmatterJSON].self))
        }
    }

    var viewValue: ViewValue {
        switch self {
        case .null, .object: .empty
        case .bool(let flag): .bool(flag)
        case .integer(let number): .number(Double(number))
        case .double(let number): .number(number)
        case .string(let text): ViewValue.infer(text)
        case .array(let items): .list(items.map(\.viewValue))
        }
    }

    /// The properties of a note; empty when there is no frontmatter or the JSON is damaged.
    static func properties(of json: String?) -> [String: ViewValue] {
        guard let json, let data = json.data(using: .utf8),
            case .object(let object)? = try? JSONDecoder().decode(FrontmatterJSON.self, from: data)
        else { return [:] }
        return object.mapValues(\.viewValue)
    }
}
