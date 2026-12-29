import Foundation

/// A day of the Gregorian calendar, as the name of a journal entry carries it.
public struct JournalDate: Sendable, Hashable, Comparable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    /// Nil for a day that does not exist.
    public init?(year: Int, month: Int, day: Int) {
        guard (1...9999).contains(year), (1...12).contains(month), day >= 1 else { return nil }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard day <= lengths[month - 1] else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    /// `YYYY-MM-DD` in ASCII digits.
    public init?(_ text: some StringProtocol) {
        let scalars = Array(String(text).unicodeScalars)
        guard scalars.count == 10, scalars[4] == "-", scalars[7] == "-" else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            scalars[range].reduce(0 as Int?) { total, scalar in
                guard let total, ("0"..."9").contains(scalar) else { return nil }
                return total * 10 + Int(scalar.value - 48)
            }
        }
        guard let year = number(0..<4), let month = number(5..<7), let day = number(8..<10) else { return nil }
        self.init(year: year, month: month, day: day)
    }

    public var description: String {
        func padded(_ value: Int, _ width: Int) -> String {
            let text = String(value)
            return String(repeating: "0", count: width - text.count) + text
        }
        return "\(padded(year, 4))-\(padded(month, 2))-\(padded(day, 2))"
    }

    public static func < (a: JournalDate, b: JournalDate) -> Bool {
        (a.year, a.month, a.day) < (b.year, b.month, b.day)
    }
}

/// The name of a journal entry (ADR 0015): a note, readable or protected, whose name starts with its date, followed
/// by nothing or by a space. New entries are `2026-12-29.md`, then `2026-12-29 2.md`.
public struct JournalEntryName: Sendable, Hashable, Comparable {
    public let fileName: String
    public let date: JournalDate
    /// The place of the entry among those of its day; nil when something else than a number follows the date.
    public let number: Int?
    public let isProtected: Bool
    /// What follows the date and the space, empty for the first entry of a day.
    private let rest: String

    private static let noteSuffix = ".md"

    public init?(fileName: String) {
        var stem = fileName
        let isProtected = stem.lowercased().hasSuffix(Vault.lockedSuffix)
        if isProtected { stem = String(stem.dropLast(Vault.lockedSuffix.count)) }
        guard stem.lowercased().hasSuffix(Self.noteSuffix) else { return nil }
        stem = String(stem.dropLast(Self.noteSuffix.count))
        let scalars = stem.unicodeScalars
        guard let date = JournalDate(String(scalars.prefix(10))) else { return nil }
        let after = String(scalars.dropFirst(10))
        guard after.isEmpty || after.unicodeScalars.first == " " else { return nil }
        self.fileName = fileName
        self.date = date
        self.isProtected = isProtected
        rest = String(after.unicodeScalars.dropFirst())
        if after.isEmpty {
            number = 1
        } else {
            number = rest.unicodeScalars.allSatisfy { ("0"..."9").contains($0) } ? Int(rest) : nil
        }
    }

    /// The entry at a path inside the journal folder; files among the attachments are none.
    public static func entry(at path: String) -> JournalEntryName? {
        let components = VaultPath.components(path)
        guard let name = components.last,
            !components.dropLast().contains(where: { VaultPath.folded($0) == "attachments" })
        else { return nil }
        return JournalEntryName(fileName: name)
    }

    /// Numbered entries of a day in their order, the others after them by name.
    public static func < (a: JournalEntryName, b: JournalEntryName) -> Bool {
        if a.date != b.date { return a.date < b.date }
        let (x, y) = (a.number ?? .max, b.number ?? .max)
        return x == y ? a.fileName < b.fileName : x < y
    }

    /// The name of a new entry of `date` in a folder that holds `fileNames`: after the highest number of that day.
    public static func new(on date: JournalDate, among fileNames: [String], isProtected: Bool) -> String {
        let numbers = Set(
            fileNames.compactMap(JournalEntryName.init(fileName:)).filter { $0.date == date }.compactMap(\.number))
        var number = numbers.max().map { $0 < .max ? $0 + 1 : 2 }
        // Somebody else may have named an entry with the highest number there is: then the first free one.
        while let taken = number, numbers.contains(taken) { number = taken + 1 }
        let stem = number.map { "\(date) \($0)" } ?? "\(date)"
        return stem + noteSuffix + (isProtected ? Vault.lockedSuffix : "")
    }

    /// The name of this entry after its date changes to `date`, in a folder that holds `fileNames`. A title stays.
    public func fileName(on date: JournalDate, among fileNames: [String]) -> String {
        guard date != self.date else { return fileName }
        guard number == nil else {
            return Self.new(on: date, among: fileNames, isProtected: isProtected)
        }
        let taken = Set(fileNames.compactMap { JournalEntryName(fileName: $0)?.stem })
        var stem = "\(date) \(rest)"
        var next = 2
        while taken.contains(VaultPath.folded(stem)) {
            stem = "\(date) \(rest) \(next)"
            next += 1
        }
        return stem + Self.noteSuffix + (isProtected ? Vault.lockedSuffix : "")
    }

    /// The name without its extensions, as compared: a readable and a protected entry must not share it.
    private var stem: String {
        VaultPath.folded(rest.isEmpty ? "\(date)" : "\(date) \(rest)")
    }
}
