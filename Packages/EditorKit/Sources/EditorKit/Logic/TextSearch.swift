import Foundation

/// The options of a search in the text of a note (docs/03, "Hledání v poznámce").
public struct SearchOptions: Sendable, Equatable {
    public var caseSensitive: Bool
    public var wholeWord: Bool
    public var regex: Bool
    /// A match only where a word begins (the system find panel of iOS offers it).
    public var wordStart: Bool

    public init(caseSensitive: Bool = false, wholeWord: Bool = false, regex: Bool = false, wordStart: Bool = false) {
        self.caseSensitive = caseSensitive
        self.wholeWord = wholeWord
        self.regex = regex
        self.wordStart = wordStart
    }
}

/// What a search found.
public enum SearchOutcome: Sendable, Equatable {
    /// The matches in order (UTF-16 ranges); empty for an empty query. Empty matches (a pattern such as `^` or
    /// `a*` can match no text) are left out: there is nothing to show or to select.
    case matches([NSRange])
    /// The query is a regular expression that does not compile. Nothing is found and nothing is replaced.
    case invalidPattern
}

/// Searching and replacing in a text, without any view: the logic behind ⌘F. The text is one string, ranges are
/// UTF-16 offsets as everywhere in the editor.
///
/// A plain query is taken literally. With `regex` the query is an ICU regular expression (`NSRegularExpression`)
/// where `^` and `$` match at every line, and the replacement is a template in which `$1` is the first group and
/// `\$` a dollar sign. `wholeWord` allows a match only when no letter, digit or underscore touches it on either
/// side, so it works for a query that itself starts or ends with something other than a letter.
public enum TextSearch {
    /// Every match of `query` in `text`.
    public static func search(_ query: String, in text: String, options: SearchOptions) -> SearchOutcome {
        guard !query.isEmpty else { return .matches([]) }
        guard let expression = expression(for: query, options: options) else { return .invalidPattern }
        return .matches(results(of: expression, in: text).map(\.range))
    }

    /// The text that replaces the match at `range` (`nil` when the query is invalid or nothing matches there).
    public static func replacement(
        for range: NSRange, query: String, template: String, in text: String, options: SearchOptions
    ) -> String? {
        guard let expression = expression(for: query, options: options) else { return nil }
        guard let result = results(of: expression, in: text).first(where: { $0.range == range }) else { return nil }
        return replacementText(for: result, in: text, template: template, options: options, expression: expression)
    }

    /// One edit that replaces every match (so it is a single step of the undo history), and the number of
    /// matches. `nil` when the query is empty or invalid, or nothing matches. The edit spans from the first match
    /// to the last one and leaves the caret behind it.
    public static func replaceAll(
        _ query: String, with template: String, in text: String, options: SearchOptions
    ) -> (edit: TextEdit, count: Int)? {
        guard !query.isEmpty, let expression = expression(for: query, options: options) else { return nil }
        let found = results(of: expression, in: text)
        guard let first = found.first else { return nil }
        let source = text as NSString
        var replaced = ""
        var cursor = first.range.location
        for result in found {
            replaced += source.substring(with: NSRange(location: cursor, length: result.range.location - cursor))
            replaced += replacementText(
                for: result, in: text, template: template, options: options, expression: expression)
            cursor = result.range.location + result.range.length
        }
        let span = NSRange(location: first.range.location, length: cursor - first.range.location)
        let caret = first.range.location + (replaced as NSString).length
        let edit = TextEdit(range: span, replacement: replaced, selection: NSRange(location: caret, length: 0))
        return (edit, found.count)
    }

    /// The index of the match to go to from `selection`: forward the first one that starts at or after its end,
    /// backward the last one that starts before its start, wrapping around at the ends of the text. `nil` when
    /// there are no matches.
    public static func neighbor(of selection: NSRange, in matches: [NSRange], forward: Bool) -> Int? {
        guard !matches.isEmpty else { return nil }
        if forward {
            let from = selection.length > 0 ? selection.location + selection.length : selection.location
            return matches.firstIndex { $0.location >= from } ?? 0
        }
        return matches.lastIndex { $0.location < selection.location } ?? matches.count - 1
    }

    /// The index of the match a new query starts at: the first one at or after the caret, or the first one.
    public static func start(from caret: Int, in matches: [NSRange]) -> Int? {
        guard !matches.isEmpty else { return nil }
        return matches.firstIndex { $0.location >= caret } ?? 0
    }

    // MARK: Implementation

    private static func expression(for query: String, options: SearchOptions) -> NSRegularExpression? {
        var pattern = options.regex ? query : NSRegularExpression.escapedPattern(for: query)
        if options.wholeWord {
            pattern = "(?<![\\p{L}\\p{N}_])(?:\(pattern))(?![\\p{L}\\p{N}_])"
        }
        if options.wordStart {
            pattern = "(?<![\\p{L}\\p{N}_])(?:\(pattern))"
        }
        var flags: NSRegularExpression.Options = [.anchorsMatchLines]
        if !options.caseSensitive { flags.insert(.caseInsensitive) }
        return try? NSRegularExpression(pattern: pattern, options: flags)
    }

    private static func results(of expression: NSRegularExpression, in text: String) -> [NSTextCheckingResult] {
        expression.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
            .filter { $0.range.length > 0 }
    }

    private static func replacementText(
        for result: NSTextCheckingResult, in text: String, template: String, options: SearchOptions,
        expression: NSRegularExpression
    ) -> String {
        let usable = options.regex ? template : NSRegularExpression.escapedTemplate(for: template)
        return expression.replacementString(for: result, in: text, offset: 0, template: usable)
    }
}
