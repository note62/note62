import Foundation

/// The tokens of the text of a diagram file, kept up to date with its edits (docs/03). After an edit only the
/// lines around it are scanned again, and as many more as it takes for a block comment (`/' … '/`, `/* … */`)
/// that the edit opened or closed. The AppKit part feeds it with the edits of the text storage.
public struct DiagramSyntaxModel: Sendable {
    public let language: DiagramLanguage
    private let scanner: DiagramLineScanner
    private var units: [UInt16]
    /// Ordered by start; none crosses a line.
    private var tokens: [DiagramToken] = []

    public init(_ text: String, language: DiagramLanguage) {
        self.language = language
        scanner = DiagramLineScanner(language: language)
        units = Array(text.utf16)
        var inComment = false
        var start = 0
        while start < units.count {
            let end = lineEnd(from: start)
            let result = scanner.scan(units, from: start, to: end, inComment: inComment)
            tokens.append(contentsOf: result.tokens)
            inComment = result.continues
            start = end
        }
    }

    /// Length of the text in UTF-16 code units.
    public var length: Int { units.count }

    /// All tokens (tests, and a full highlight).
    public var allTokens: [DiagramToken] { tokens }

    /// The tokens that intersect `range` (UTF-16 offsets).
    public func tokens(in range: Range<Int>) -> [DiagramToken] {
        guard range.lowerBound < range.upperBound else { return [] }
        var index = firstToken(endingAfter: range.lowerBound)
        var result: [DiagramToken] = []
        while index < tokens.count, tokens[index].range.lowerBound < range.upperBound {
            result.append(tokens[index])
            index += 1
        }
        return result
    }

    /// Applies an edit of the text (UTF-16 offsets, as `NSTextStorage` reports them). Returns the range of the
    /// text (whole lines, in the new text) whose tokens changed.
    @discardableResult
    public mutating func replace(_ range: Range<Int>, with replacement: String) -> Range<Int> {
        let lower = min(max(range.lowerBound, 0), units.count)
        let upper = min(max(range.upperBound, lower), units.count)
        let newUnits = Array(replacement.utf16)
        let delta = newUnits.count - (upper - lower)
        let scanStart = lineStart(containing: lower)
        let editEnd = lower + newUnits.count
        units.replaceSubrange(lower..<upper, with: newUnits)

        var inComment = continuesBeforeLine(at: scanStart, in: tokens)
        var fresh: [DiagramToken] = []
        var position = scanStart
        while position < units.count {
            let end = lineEnd(from: position)
            let result = scanner.scan(units, from: position, to: end, inComment: inComment)
            fresh.append(contentsOf: result.tokens)
            inComment = result.continues
            position = end
            // Past the edit, a line that starts in the same state as it did before leaves the rest as it was.
            if position > editEnd, settled(at: position, delta: delta, inComment: inComment) { break }
        }
        splice(fresh, from: scanStart, oldStop: position - delta, delta: delta)
        return scanStart..<position
    }

    /// The tokens after the line that ends at `position` are as they were: the text ends there, or the line after
    /// it starts in the same state as the one at the matching place of the old text.
    private func settled(at position: Int, delta: Int, inComment: Bool) -> Bool {
        position == units.count || continuesBeforeLine(at: position - delta, in: tokens) == inComment
    }

    // MARK: Lines

    private func lineEnd(from start: Int) -> Int {
        var end = start
        while end < units.count {
            end += 1
            if units[end - 1] == 0x0A { break }
        }
        return end
    }

    private func lineStart(containing offset: Int) -> Int {
        var start = offset
        while start > 0, units[start - 1] != 0x0A { start -= 1 }
        return start
    }

    // MARK: Tokens

    /// The index of the first token that ends after `offset`.
    private func firstToken(endingAfter offset: Int) -> Int {
        var low = 0
        var high = tokens.count
        while low < high {
            let mid = (low + high) / 2
            if tokens[mid].range.upperBound > offset { high = mid } else { low = mid + 1 }
        }
        return low
    }

    /// Whether the line that starts at `offset` begins inside a block comment: the line before ends in one.
    private func continuesBeforeLine(at offset: Int, in tokens: [DiagramToken]) -> Bool {
        guard offset > 0 else { return false }
        var low = 0
        var high = tokens.count
        while low < high {
            let mid = (low + high) / 2
            if tokens[mid].range.upperBound >= offset { high = mid } else { low = mid + 1 }
        }
        guard low < tokens.count else { return false }
        return tokens[low].range.contains(offset - 1) && tokens[low].continues
    }

    /// Replaces the tokens of the old lines `start..<oldStop` with `fresh` and moves the ones after them.
    private mutating func splice(_ fresh: [DiagramToken], from start: Int, oldStop: Int, delta: Int) {
        var head = 0
        var high = tokens.count
        while head < high {
            let mid = (head + high) / 2
            if tokens[mid].range.lowerBound >= start { high = mid } else { head = mid + 1 }
        }
        var tail = head
        while tail < tokens.count, tokens[tail].range.lowerBound < oldStop { tail += 1 }
        var moved = Array(tokens[tail...])
        for index in moved.indices {
            moved[index].range = (moved[index].range.lowerBound + delta)..<(moved[index].range.upperBound + delta)
        }
        tokens.replaceSubrange(head..., with: fresh + moved)
    }
}
