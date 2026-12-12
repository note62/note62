import Foundation

extension NoteText {
    /// The bytes to store for `text` when it replaces a file that has the bytes `original` (issue 252, docs/01).
    ///
    /// The text is normalized (``normalized(_:)``) and then dressed in the form the file already has: the BOM stays,
    /// and the line endings stay. A file with one kind of line ending (`\n`, `\r\n` or a lone `\r`) keeps it for every
    /// line, new ones included. A file that mixes them keeps the ending of every line that is unchanged (lines are
    /// matched by their text, not by their number; a line that was edited keeps its own ending); a line that is new
    /// gets the ending that most lines of the file have (the first one wins on a tie). A new file (`original` is `nil` or empty) is UTF-8 without BOM and with
    /// `\n`. The final newline is not preserved: a non-empty note always ends with exactly one.
    public static func stored(_ text: String, like original: Data?) -> Data {
        let normalized = Self.normalized(text)
        guard let original, !original.isEmpty else { return Data(normalized.utf8) }
        let hasBOM = original.starts(with: bomBytes)
        let body = Array(hasBOM ? original.dropFirst(bomBytes.count) : original[...])
        // The common case: nothing to restore, no scan of lines.
        if !hasBOM, !body.contains(0x0D) { return Data(normalized.utf8) }

        var output = Data(hasBOM ? bomBytes : [])
        let old = SourceLines(body)
        let new = Array(normalized.utf8)
        if old.isUniform {
            output.append(contentsOf: replacingNewlines(in: new, with: old.dominant.bytes))
        } else {
            output.append(contentsOf: mixed(new, old))
        }
        return output
    }

    private static let bomBytes: [UInt8] = [0xEF, 0xBB, 0xBF]

    /// The kind of line ending of a line of a file.
    fileprivate enum Ending: Sendable {
        case lf, crlf, cr
        var bytes: [UInt8] {
            switch self {
            case .lf: return [0x0A]
            case .crlf: return [0x0D, 0x0A]
            case .cr: return [0x0D]
            }
        }
    }

    /// The lines of the bytes of a file, each with its ending (`nil` for a last line without one).
    fileprivate struct SourceLines {
        let contents: [[UInt8]]
        let endings: [Ending?]
        /// The ending most lines have; the first one that reaches the highest count wins. `\n` without any line end.
        let dominant: Ending
        /// Whether all terminated lines have the same ending (so no matching of lines is needed).
        let isUniform: Bool

        init(_ bytes: [UInt8]) {
            var contents: [[UInt8]] = []
            var endings: [Ending?] = []
            var counts: [Ending: Int] = [:]
            var order: [Ending] = []
            var start = 0
            var index = 0
            while index < bytes.count {
                let ending: Ending
                switch bytes[index] {
                case 0x0A: ending = .lf
                case 0x0D: ending = index + 1 < bytes.count && bytes[index + 1] == 0x0A ? .crlf : .cr
                default:
                    index += 1
                    continue
                }
                contents.append(Array(bytes[start..<index]))
                endings.append(ending)
                if counts[ending] == nil { order.append(ending) }
                counts[ending, default: 0] += 1
                index += ending.bytes.count
                start = index
            }
            if start < bytes.count {
                contents.append(Array(bytes[start...]))
                endings.append(nil)
            }
            var best = Ending.lf
            var bestCount = 0
            for ending in order where counts[ending, default: 0] > bestCount {
                best = ending
                bestCount = counts[ending, default: 0]
            }
            self.contents = contents
            self.endings = endings
            dominant = best
            isUniform = order.count <= 1
        }
    }

    private static func replacingNewlines(in bytes: [UInt8], with ending: [UInt8]) -> [UInt8] {
        if ending == [0x0A] { return bytes }
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count + bytes.count / 20)
        for byte in bytes {
            if byte == 0x0A { result.append(contentsOf: ending) } else { result.append(byte) }
        }
        return result
    }

    /// `new` (normalized, `\n`) with the endings of the lines that `old` has and the dominant ending for new lines.
    private static func mixed(_ new: [UInt8], _ old: SourceLines) -> [UInt8] {
        var newLines = new.split(separator: 0x0A, omittingEmptySubsequences: false).map { Array($0) }
        // A normalized text ends with a newline (or is empty): the piece after the last one is not a line.
        if !newLines.isEmpty { newLines.removeLast() }

        // The first and last lines that are the same keep their endings by position; the middle is matched by a diff.
        var head = 0
        while head < newLines.count, head < old.contents.count, newLines[head] == old.contents[head] { head += 1 }
        var tail = 0
        let (newCount, oldCount) = (newLines.count, old.contents.count)
        func sameFromEnd(_ offset: Int) -> Bool {
            newLines[newCount - 1 - offset] == old.contents[oldCount - 1 - offset]
        }
        while tail < newCount - head && tail < oldCount - head && sameFromEnd(tail) { tail += 1 }

        var source = [Int?](repeating: nil, count: newLines.count)
        for offset in 0..<head { source[offset] = offset }
        for offset in 0..<tail { source[newLines.count - 1 - offset] = old.contents.count - 1 - offset }
        let newMiddle = Array(newLines[head..<(newLines.count - tail)])
        let oldMiddle = Array(old.contents[head..<(old.contents.count - tail)])
        let difference = newMiddle.difference(from: oldMiddle)
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var oldOffset = 0
        var newOffset = 0
        while oldOffset < oldMiddle.count || newOffset < newMiddle.count {
            let bothLeft = oldOffset < oldMiddle.count && newOffset < newMiddle.count
            if bothLeft && !removed.contains(oldOffset) && !inserted.contains(newOffset) {
                source[head + newOffset] = head + oldOffset
                oldOffset += 1
                newOffset += 1
                continue
            }
            // Lines that were replaced (a run of removed and a run of added lines between two equal lines): the
            // n-th new line takes the ending of the n-th old one, so an edited line keeps its ending. Lines beyond
            // that are new.
            var oldRun: [Int] = []
            var newRun: [Int] = []
            while oldOffset < oldMiddle.count, removed.contains(oldOffset) {
                oldRun.append(oldOffset)
                oldOffset += 1
            }
            while newOffset < newMiddle.count, inserted.contains(newOffset) {
                newRun.append(newOffset)
                newOffset += 1
            }
            if oldRun.isEmpty && newRun.isEmpty { break }
            for (removedLine, addedLine) in zip(oldRun, newRun) { source[head + addedLine] = head + removedLine }
        }

        var result: [UInt8] = []
        result.reserveCapacity(new.count + new.count / 20)
        for (index, line) in newLines.enumerated() {
            result.append(contentsOf: line)
            let ending = source[index].flatMap { old.endings[$0] } ?? old.dominant
            result.append(contentsOf: ending.bytes)
        }
        return result
    }
}
