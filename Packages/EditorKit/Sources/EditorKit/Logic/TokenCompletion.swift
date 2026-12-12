import Foundation
import TasksKit

/// A tag of the vault with the number of notes that use it, for the suggestions after `#`.
public struct EditorTag: Equatable, Sendable {
    public var name: String
    public var count: Int

    public init(name: String, count: Int) {
        self.name = name
        self.count = count
    }
}

/// The suggestions of `every …` and `#tag` (docs/03, "Našeptávání"). They share the list and the keys of the
/// suggestions of links; this is the part that needs no UI.
public enum TokenCompletion {
    /// How many suggestions the list shows at most.
    public static let limit = 30

    private static func isTagCharacter(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar)
            || CharacterSet.nonBaseCharacters.contains(scalar) || scalar == "-" || scalar == "_" || scalar == "/"
    }

    private static func isRecurrenceCharacter(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return scalar.isASCII && (CharacterSet.letters.contains(scalar) || scalar == ",")
    }

    // MARK: Context

    /// The completion of a word the caret is in: the recurrence behind `every ` of a task, or a tag behind `#`.
    /// The caller does not ask in code or frontmatter.
    public static func context(in text: NSString, caret: Int) -> LinkCompletionContext? {
        guard caret >= 0, caret <= text.length else { return nil }
        let parts = text.lineParts(at: caret)
        guard caret >= parts.content.location, caret <= NSMaxRange(parts.content) else { return nil }
        let before = text.substring(
            with: NSRange(location: parts.content.location, length: caret - parts.content.location))
        return recurrenceContext(line: text.substring(with: parts.content), before: before, caret: caret, text: text)
            ?? tagContext(before: before, caret: caret, text: text, lineStart: parts.content.location)
    }

    private static func extent(of text: NSString, from caret: Int, while accepts: (unichar) -> Bool) -> Int {
        var end = caret
        while end < text.length, accepts(text.character(at: end)) { end += 1 }
        return end - caret
    }

    /// The text of the first group of `pattern` at the end of `before`, if it matches.
    private static func captured(_ pattern: String, in before: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
            let match = regex.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length)),
            match.numberOfRanges > 1
        else { return nil }
        return (before as NSString).substring(with: match.range(at: 1))
    }

    private static func recurrenceContext(
        line: String, before: String, caret: Int, text: NSString
    ) -> LinkCompletionContext? {
        guard ListLine.parse(line)?.checkbox != nil,
            let query = captured(#"(?:^|\s)every ((?:\d{1,4} )?[A-Za-z]*(?:,[A-Za-z]*)*)$"#, in: before)
        else { return nil }
        let queryLength = (query as NSString).length
        guard !DatePicking.isLiteral(in: text, at: caret - queryLength - 1) else { return nil }
        let after = extent(of: text, from: caret) { isRecurrenceCharacter($0) }
        return LinkCompletionContext(
            stage: .recurrence, isEmbed: false, query: query,
            range: NSRange(location: caret - queryLength, length: queryLength + after), trailing: .open)
    }

    private static func tagContext(
        before: String, caret: Int, text: NSString, lineStart: Int
    ) -> LinkCompletionContext? {
        guard let query = captured(#"(?:^|\s)#([^\s#\[\]]*)$"#, in: before) else { return nil }
        let units = Array(query.utf16)
        guard !DatePicking.isLiteral(in: text, at: caret - units.count - 1) else { return nil }
        guard units.allSatisfy(isTagCharacter) else { return nil }
        // A tag starts with a letter (`#1` is a number); an empty `#` at the start of a line begins a heading.
        if let first = query.unicodeScalars.first, !first.properties.isAlphabetic { return nil }
        if query.isEmpty {
            let lead = (before as NSString).substring(to: (before as NSString).length - 1)
            if lead.allSatisfy({ $0 == " " || $0 == "\t" || $0 == ">" }) { return nil }
        }
        let after = extent(of: text, from: caret, while: isTagCharacter)
        return LinkCompletionContext(
            stage: .tag, isEmbed: false, query: query,
            range: NSRange(location: caret - units.count, length: units.count + after), trailing: .open)
    }

    // MARK: Suggestions

    private static let weekdays = TaskWeekday.allCases.map(\.rawValue)
    private static let simple = ["day", "week", "month", "year", "2 weeks", "2 months", "mon,wed,fri", "sat,sun"]

    private static func units(for count: Int) -> [String] {
        TaskRecurrence.Unit.allCases.map { "\(count) \($0.rawValue)" + (count == 1 ? "" : "s") }
    }

    /// Whether `every <query>` is a valid recurrence as typed: the whole query is the recurrence, not just a
    /// valid start of it (`every mon,t` reads as `every mon` followed by text).
    public static func isCompleteRecurrence(_ query: String) -> Bool {
        guard let recurrence = TaskItem.parse(line: "- [ ] a every " + query)?.recurrence else { return false }
        return recurrence.token.lowercased() == ("every " + query).lowercased()
    }

    /// What may follow `every `: `day`, `week`, `month`, `year`, `2 weeks`…, the days of the week and lists of
    /// them (`mon,thu`), narrowed by what was typed.
    public static func recurrenceSuggestions(query: String) -> [LinkSuggestion] {
        let typed = query.lowercased()
        var candidates: [String] = []
        if let comma = typed.lastIndex(of: ",") {
            // `mon,t` offers the days that are not in the list yet.
            let head = String(typed[...comma])
            let used = Set(head.split(separator: ",").map(String.init))
            candidates = weekdays.filter { !used.contains($0) }.map { head + $0 }
        } else if let space = typed.firstIndex(of: " ") {
            // `2 w` offers the units for the number.
            if let count = Int(typed[..<space]), count >= 1 { candidates = units(for: count) }
        } else if let count = Int(typed), count >= 1 {
            candidates = units(for: count)
        } else {
            candidates = simple + weekdays
        }
        return candidates.filter { $0.hasPrefix(typed) && $0 != typed }.prefix(limit).map {
            LinkSuggestion(kind: .recurrence, title: "every " + $0, insertText: $0)
        }
    }

    /// The tags that match what was typed after `#` (see `TagIndex`). Builds the index of `tags` on every call;
    /// a caller that asks on every keystroke keeps a `TagIndex` and uses `suggestions(query:)`.
    public static func tagSuggestions(query: String, tags: [EditorTag]) -> [LinkSuggestion] {
        TagIndex(tags).suggestions(query: query)
    }
}

/// The tags of the vault prepared for the suggestions after `#`: the tags and their parents folded and ordered
/// once, so a keystroke only walks the list until it has enough matches (a vault has thousands of tags).
///
/// A tag `a/b/c` also stands for its parents `a` and `a/b` (their count is the sum of what lies under them), so a
/// nested tag can be typed level by level. Tags differ by case and diacritics (`Kolo` is not `kolo`), only the
/// matching of the typed word ignores both. A word matches at the start of the tag or of one of its levels;
/// with a `/` typed the path has to start with it. The most used come first.
public struct TagIndex: Equatable, Sendable {
    private struct Entry: Equatable, Sendable {
        var name: String
        var count: Int
        var folded: String
        var deeperLevels: [String]
    }

    private let entries: [Entry]

    public init(_ tags: [EditorTag]) {
        var known: [String: EditorTag] = [:]
        for tag in tags {
            let name = tag.name.precomposedStringWithCanonicalMapping
            let levels = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard !levels.contains(where: \.isEmpty) else { continue }
            for depth in 1...levels.count {
                let path = levels[0..<depth].joined(separator: "/")
                var entry = known[path] ?? EditorTag(name: path, count: 0)
                entry.count += tag.count
                known[path] = entry
            }
        }
        let ordered = known.values.sorted { left, right in
            if left.count != right.count { return left.count > right.count }
            return left.name.localizedStandardCompare(right.name) == .orderedAscending
        }
        entries = ordered.map { tag in
            let folded = DatePicking.fold(tag.name)
            return Entry(
                name: tag.name, count: tag.count, folded: folded,
                deeperLevels: folded.split(separator: "/").dropFirst().map(String.init))
        }
    }

    public func suggestions(query: String) -> [LinkSuggestion] {
        let typed = DatePicking.fold(query)
        var found = Array(
            entries.lazy.filter { typed.isEmpty || $0.folded.hasPrefix(typed) }.prefix(TokenCompletion.limit))
        if found.count < TokenCompletion.limit, !typed.contains("/") {
            let more = entries.lazy.filter { entry in
                !entry.folded.hasPrefix(typed) && entry.deeperLevels.contains { $0.hasPrefix(typed) }
            }.prefix(TokenCompletion.limit - found.count)
            found.append(contentsOf: more)
        }
        return found.map {
            LinkSuggestion(kind: .tag, title: "#" + $0.name, detail: String($0.count), insertText: $0.name)
        }
    }
}
