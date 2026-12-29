import Foundation

#if canImport(Accelerate)
import Accelerate
#endif

/// Where the logical lines of a text start, for the line numbers of the gutter. A line ends at `\n`, so a wrapped
/// line is still one line. The index follows the edits of the text instead of being built again, so typing in a
/// large file does not scan it: an edit only changes the entries it touches and shifts the ones after it.
struct LineIndex: Equatable {
    /// The UTF-16 offset of the first character of every line; the first line starts at 0. `Int32` lets an edit
    /// shift the lines after it with one vectorized add, also in a debug build (a note is far below 2 GB).
    private(set) var starts: [Int32] = [0]
    /// The length of the text the index describes, in UTF-16 units.
    private(set) var length = 0

    init() {}

    init(_ text: NSString) {
        length = text.length
        var offset = 0
        let chunk = 16_384
        var buffer = [unichar](repeating: 0, count: chunk)
        while offset < length {
            let size = min(chunk, length - offset)
            text.getCharacters(&buffer, range: NSRange(location: offset, length: size))
            for index in 0..<size where buffer[index] == 10 { starts.append(Int32(clamping: offset + index + 1)) }
            offset += size
        }
    }

    /// The number of lines (an empty text has one).
    var count: Int { starts.count }

    /// The 0-based line that holds the character at `offset` (an offset past the end is on the last line).
    func line(at offset: Int) -> Int {
        let offset = Int32(clamping: offset)
        var low = 0
        var high = starts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= offset { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// The offset of the first character of the 0-based `line` (a line past the end gives the last one).
    func start(ofLine line: Int) -> Int { Int(starts[min(max(line, 0), starts.count - 1)]) }

    /// The text changed: `range` of the old text became `replacement`.
    mutating func replace(_ range: NSRange, with replacement: NSString) {
        var added: [Int32] = []
        var position = 0
        while position < replacement.length {
            let found = replacement.range(
                of: "\n", options: [.literal], range: NSRange(location: position, length: replacement.length - position)
            )
            if found.location == NSNotFound { break }
            added.append(Int32(clamping: range.location + found.location + 1))
            position = found.location + 1
        }
        let first = firstIndex(greaterThan: range.location)
        let last = firstIndex(greaterThan: range.location + range.length)
        let delta = replacement.length - range.length
        if delta != 0, last < starts.count {
            #if canImport(Accelerate)
            var amount = Int32(clamping: delta)
            starts.withUnsafeMutableBufferPointer { buffer in
                let tail = buffer.baseAddress! + last
                vDSP_vsaddi(tail, 1, &amount, tail, 1, vDSP_Length(buffer.count - last))
            }
            #else
            let amount = Int32(clamping: delta)
            for index in last..<starts.count { starts[index] &+= amount }
            #endif
        }
        starts.replaceSubrange(first..<last, with: added)
        length += delta
    }

    /// Follows an edit as a text storage reports it: `edited` of the new `text`, `delta` longer than what it
    /// replaced. An index that does not fit the text before the edit is built again.
    mutating func update(edited: NSRange, changeInLength delta: Int, in text: NSString) {
        let old = NSRange(location: edited.location, length: edited.length - delta)
        if old.length >= 0, NSMaxRange(old) <= length, length + delta == text.length {
            replace(old, with: text.substring(with: edited) as NSString)
        } else {
            self = LineIndex(text)
        }
    }

    /// The index of the first start that is greater than `offset`.
    private func firstIndex(greaterThan offset: Int) -> Int {
        let offset = Int32(clamping: offset)
        var low = 0
        var high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] > offset { high = middle } else { low = middle + 1 }
        }
        return low
    }
}
