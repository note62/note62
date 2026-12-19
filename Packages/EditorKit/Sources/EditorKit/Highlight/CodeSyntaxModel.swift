import Foundation

/// The language of a whole file of code that the editor highlights (docs/03, #832): the plain text of a data file.
public enum CodeFileLanguage: Sendable, Hashable, CaseIterable {
    case json
    case yaml
    case xml
    case html

    /// The language of the info string of a fence (`json`, `yaml`, `yml`, `xml`, `html`, `htm`), `nil` for any other.
    public init?(info: String) {
        switch info.lowercased() {
        case "json": self = .json
        case "yaml", "yml": self = .yaml
        case "xml": self = .xml
        case "html", "htm": self = .html
        default: return nil
        }
    }

    var codeLanguage: CodeLanguage {
        switch self {
        case .json: .json
        case .yaml: .yaml
        // XML is scanned as markup, like HTML
        case .xml, .html: .html
        }
    }
}

/// What the highlighting of a plain text file needs from the tokens of its text: the tokens of a range, and the
/// update after an edit (the range of lines whose tokens changed).
protocol FileTokenModel: Sendable {
    func tokens(in range: Range<Int>) -> [DiagramToken]
    @discardableResult mutating func replace(_ range: Range<Int>, with replacement: String) -> Range<Int>
}

extension DiagramSyntaxModel: FileTokenModel {}

/// The tokens of the text of a file of code, kept up to date with its edits. After an edit the lines around it are
/// scanned again, and as many more as it takes for the state that goes from line to line (a string or a comment that
/// is open) to be what it was.
struct CodeSyntaxModel: FileTokenModel {
    private let scanner: CodeLineScanner
    private var units: [UInt16]
    /// Ordered by start; none crosses a line.
    private var tokens: [DiagramToken] = []
    /// The start of every line, and the state the scan of the line began in.
    private var lineStarts: [Int] = []
    private var entryStates: [CodeScanState] = []

    init(_ text: String, language: CodeFileLanguage) {
        scanner = CodeLineScanner(language: language.codeLanguage)
        units = Array(text.utf16)
        var state = CodeScanState.none
        var start = 0
        while start < units.count {
            let end = lineEnd(from: start)
            lineStarts.append(start)
            entryStates.append(state)
            let result = scanner.scan(units, from: start, to: end, state: state)
            tokens.append(contentsOf: result.tokens)
            state = result.state
            start = end
        }
    }

    var allTokens: [DiagramToken] { tokens }

    func tokens(in range: Range<Int>) -> [DiagramToken] {
        guard range.lowerBound < range.upperBound else { return [] }
        var low = 0
        var high = tokens.count
        while low < high {
            let mid = (low + high) / 2
            if tokens[mid].range.upperBound > range.lowerBound { high = mid } else { low = mid + 1 }
        }
        var result: [DiagramToken] = []
        while low < tokens.count, tokens[low].range.lowerBound < range.upperBound {
            result.append(tokens[low])
            low += 1
        }
        return result
    }

    /// Applies an edit of the text (UTF-16 offsets). Returns the range of the text (whole lines, in the new text)
    /// whose tokens changed.
    @discardableResult
    mutating func replace(_ range: Range<Int>, with replacement: String) -> Range<Int> {
        let lower = min(max(range.lowerBound, 0), units.count)
        let upper = min(max(range.upperBound, lower), units.count)
        let newUnits = Array(replacement.utf16)
        let delta = newUnits.count - (upper - lower)
        let editEnd = lower + newUnits.count
        // The last line that starts at or before the edit: the rescan begins there.
        let firstLine = max(index(of: lineStarts, lastAtOrBefore: lower) ?? 0, 0)
        let scanStart = lineStarts.isEmpty ? 0 : lineStarts[firstLine]
        var state = lineStarts.isEmpty ? CodeScanState.none : entryStates[firstLine]
        units.replaceSubrange(lower..<upper, with: newUnits)

        let oldStarts = lineStarts
        let oldStates = entryStates
        let oldTokens = tokens
        var newStarts = Array(oldStarts[..<firstLine])
        var newStates = Array(oldStates[..<firstLine])
        var fresh = Array(oldTokens.prefix { $0.range.lowerBound < scanStart })
        var position = scanStart
        while position < units.count {
            let end = lineEnd(from: position)
            newStarts.append(position)
            newStates.append(state)
            let result = scanner.scan(units, from: position, to: end, state: state)
            fresh.append(contentsOf: result.tokens)
            state = result.state
            position = end
            // Past the edit, a line that starts in the same state as it did before leaves the rest as it was.
            let pastEdit = position > editEnd && position < units.count
            let old = pastEdit ? index(of: oldStarts, exactly: position - delta) : nil
            if let old, oldStates[old] == state {
                newStarts += oldStarts[old...].map { $0 + delta }
                newStates += oldStates[old...]
                let oldStart = position - delta
                fresh += oldTokens.drop { $0.range.lowerBound < oldStart }.map { token in
                    var moved = token
                    moved.range = (token.range.lowerBound + delta)..<(token.range.upperBound + delta)
                    return moved
                }
                break
            }
        }
        lineStarts = newStarts
        entryStates = newStates
        tokens = fresh
        return scanStart..<position
    }

    private func lineEnd(from start: Int) -> Int {
        var end = start
        while end < units.count {
            end += 1
            if units[end - 1] == 0x0A { break }
        }
        return end
    }

    /// The index of the last element that is at or before `offset`.
    private func index(of starts: [Int], lastAtOrBefore offset: Int) -> Int? {
        var low = 0
        var high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] > offset { high = mid } else { low = mid + 1 }
        }
        return low > 0 ? low - 1 : nil
    }

    private func index(of starts: [Int], exactly offset: Int) -> Int? {
        guard let found = index(of: starts, lastAtOrBefore: offset), starts[found] == offset else { return nil }
        return found
    }
}
