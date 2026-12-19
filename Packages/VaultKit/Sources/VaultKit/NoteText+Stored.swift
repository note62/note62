import Foundation

extension NoteText {
    /// The bytes to store for `text` when it replaces a file that has the bytes `original` (issue 252, docs/01).
    ///
    /// The text is normalized (``normalized(_:)``) and then dressed in the form the file already has: the BOM stays,
    /// and the line endings stay. A file with one kind of line ending (`\n`, `\r\n` or a lone `\r`) keeps it for
    /// every line, new ones included. A file that mixes them keeps the ending of every line that is unchanged (lines
    /// are matched by their text, not by their number; a line that was edited keeps its own ending); a line that is
    /// new gets the ending that most lines of the file have (the first one wins on a tie, see
    /// ``dominantLineEnding(of:)``). A new file (`original` is `nil` or empty) is UTF-8 without BOM and with `\n`.
    ///
    /// The end of the file: a non-empty note ends with exactly one line ending, except that a file whose last line
    /// had none stays without one as long as `text` does not end with a newline either (the typed text decides).
    public static func stored(_ text: String, like original: Data?) -> Data {
        stored(text, normalized: Self.normalized(text), like: original)
    }

    /// ``stored(_:like:)`` for the file at `path`: a data file keeps its end as it is (``normalized(_:at:)``).
    public static func stored(_ text: String, like original: Data?, at path: String) -> Data {
        stored(text, normalized: normalized(text, at: path), like: original, keepsEnd: DataFile.isDataFile(path))
    }

    private static func stored(
        _ text: String, normalized: String, like original: Data?, keepsEnd: Bool = false
    ) -> Data {
        guard let original, !original.isEmpty else { return Data(normalized.utf8) }
        let hasBOM = original.starts(with: bomBytes)
        let omitFinal =
            !keepsEnd && text.utf8.last.map { $0 != 0x0A && $0 != 0x0D } == true && original.last != 0x0A
            && original.last != 0x0D && original.count > (hasBOM ? bomBytes.count : 0)
        var output = Data(hasBOM ? bomBytes : [])
        var body = Array(normalized.utf8)
        // The common case: nothing to restore, no scan of lines.
        if original.contains(0x0D) {
            let scan = EndingScan(original.dropFirst(hasBOM ? bomBytes.count : 0))
            if scan.isUniform {
                body = replacingNewlines(in: body, with: scan.dominant.bytes)
            } else {
                body = mixed(body, SourceLines(Array(original.dropFirst(hasBOM ? bomBytes.count : 0))))
            }
        }
        if omitFinal, !body.isEmpty {
            // A body from `mixed` already lacks the ending; the others end with one.
            while let last = body.last, last == 0x0A || last == 0x0D { body.removeLast() }
        }
        output.append(contentsOf: body)
        return output
    }

    /// The line ending that most lines of `text` have (`"\r\n"`, `"\n"` or `"\r"`); the one that comes first wins on
    /// a tie, and `"\n"` is the answer for a text without a line ending. The one rule for new lines in a note.
    public static func dominantLineEnding(of text: String) -> String {
        EndingScan(text.utf8).dominant.text
    }

    /// The text for an editor: line endings `\n` only (`\r\n` and a lone `\r` become `\n`), and no BOM. The final
    /// newline is left as it is. The editor works with this form; ``stored(_:like:)`` brings the form of the file back.
    public static func withLineFeeds(_ text: String) -> String {
        let hasBOM = text.unicodeScalars.first == "\u{FEFF}"
        if !hasBOM && !text.utf8.contains(0x0D) { return text }
        var output = String.UnicodeScalarView()
        var previousWasCR = false
        for (index, scalar) in text.unicodeScalars.enumerated() {
            if index == 0 && hasBOM { continue }
            if scalar == "\r" {
                output.append("\n")
                previousWasCR = true
                continue
            }
            if !(previousWasCR && scalar == "\n") { output.append(scalar) }
            previousWasCR = false
        }
        return String(output)
    }

    /// The most (new plus old lines) squared in the middle that differs that are matched by a diff (Myers needs time
    /// and memory that grow with the size of the middle and the number of changes); bigger middles are matched by
    /// ``cheaplyMatchedLines(_:_:)``.
    private static let diffLimit = 4_000_000

    private static let bomBytes: [UInt8] = [0xEF, 0xBB, 0xBF]

    /// The kind of line ending of a line of a file.
    fileprivate enum Ending: Sendable {
        case lf, crlf, cr
        var bytes: [UInt8] { Array(text.utf8) }
        var text: String {
            switch self {
            case .lf: return "\n"
            case .crlf: return "\r\n"
            case .cr: return "\r"
            }
        }
    }

    /// One pass over the bytes of a file: which line endings it has and which one most lines have (the first one that
    /// reaches the highest count; `\n` without any line ending).
    fileprivate struct EndingScan {
        let dominant: Ending
        /// Whether all lines that have an ending have the same one (so no matching of lines is needed).
        let isUniform: Bool

        init<Bytes: Sequence>(_ bytes: Bytes) where Bytes.Element == UInt8 {
            var counts: [Ending: Int] = [:]
            var order: [Ending] = []
            var pendingCR = false
            func count(_ ending: Ending) {
                if counts[ending] == nil { order.append(ending) }
                counts[ending, default: 0] += 1
            }
            for byte in bytes {
                if pendingCR {
                    pendingCR = false
                    if byte == 0x0A {
                        count(.crlf)
                        continue
                    }
                    count(.cr)
                }
                if byte == 0x0D {
                    pendingCR = true
                } else if byte == 0x0A {
                    count(.lf)
                }
            }
            if pendingCR { count(.cr) }
            var best = Ending.lf
            var bestCount = 0
            for ending in order where counts[ending, default: 0] > bestCount {
                best = ending
                bestCount = counts[ending, default: 0]
            }
            dominant = best
            isUniform = order.count <= 1
        }
    }

    /// The lines of the bytes of a file, each with its ending (`nil` for a last line without one).
    fileprivate struct SourceLines {
        let contents: [[UInt8]]
        let endings: [Ending?]
        let dominant: Ending

        init(_ bytes: [UInt8]) {
            var contents: [[UInt8]] = []
            var endings: [Ending?] = []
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
                index += ending.bytes.count
                start = index
            }
            if start < bytes.count {
                contents.append(Array(bytes[start...]))
                endings.append(nil)
            }
            self.contents = contents
            self.endings = endings
            dominant = EndingScan(bytes).dominant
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
        // A normalized text ends with a newline (or is empty): the piece after the last one is not a line. The text of
        // a data file keeps its end as it is (#832): without a final newline the last piece is a line without ending.
        let unterminated = new.last.map { $0 != 0x0A } ?? false
        if !newLines.isEmpty, !unterminated { newLines.removeLast() }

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
        if !newMiddle.isEmpty, !oldMiddle.isEmpty {
            let size = newMiddle.count + oldMiddle.count
            let matched =
                size * size <= diffLimit
                ? matchedLines(newMiddle, oldMiddle) : cheaplyMatchedLines(newMiddle, oldMiddle)
            for (newOffset, oldOffset) in matched { source[head + newOffset] = head + oldOffset }
        }

        var endings = source.map { $0.flatMap { old.endings[$0] } ?? old.dominant }
        // A lone CR followed by an empty line that ends with LF would read as one CRLF and the empty line would
        // vanish: that line ends with CR as well.
        for index in newLines.indices.dropLast()
        where endings[index] == .cr && newLines[index + 1].isEmpty && endings[index + 1] == .lf {
            endings[index + 1] = .cr
        }
        var result: [UInt8] = []
        result.reserveCapacity(new.count + new.count / 20)
        for (index, line) in newLines.enumerated() {
            result.append(contentsOf: line)
            if unterminated, index == newLines.count - 1 { break }
            result.append(contentsOf: endings[index].bytes)
        }
        return result
    }

    /// The lines of `new` that have a counterpart in `old` (new offset to old offset): the equal lines, and the lines
    /// that were replaced (a run of removed and a run of added lines between two equal lines): the n-th new line of
    /// the run takes the ending of the n-th old one, so an edited line keeps its ending. Lines beyond that are new.
    private static func matchedLines(_ new: [[UInt8]], _ old: [[UInt8]]) -> [Int: Int] {
        let difference = new.difference(from: old)
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var matched: [Int: Int] = [:]
        var oldOffset = 0
        var newOffset = 0
        while oldOffset < old.count || newOffset < new.count {
            let bothLeft = oldOffset < old.count && newOffset < new.count
            if bothLeft && !removed.contains(oldOffset) && !inserted.contains(newOffset) {
                matched[newOffset] = oldOffset
                oldOffset += 1
                newOffset += 1
                continue
            }
            var oldRun: [Int] = []
            var newRun: [Int] = []
            while oldOffset < old.count, removed.contains(oldOffset) {
                oldRun.append(oldOffset)
                oldOffset += 1
            }
            while newOffset < new.count, inserted.contains(newOffset) {
                newRun.append(newOffset)
                newOffset += 1
            }
            if oldRun.isEmpty && newRun.isEmpty { break }
            for (removedLine, addedLine) in zip(oldRun, newRun) { matched[addedLine] = removedLine }
        }
        return matched
    }

    /// Like ``matchedLines(_:_:)`` in linear time (and `n log n` for the lookups): every line of `new` is matched,
    /// in order, with the first line of `old` that has the same content and comes after the previous match; the lines
    /// between two matches are paired by position. Not as exact as a diff (a moved block is not found), but a line
    /// that did not change keeps its ending even in a big note.
    private static func cheaplyMatchedLines(_ new: [[UInt8]], _ old: [[UInt8]]) -> [Int: Int] {
        var positions: [[UInt8]: [Int]] = [:]
        for (offset, line) in old.enumerated() { positions[line, default: []].append(offset) }
        var matched: [Int: Int] = [:]
        var anchors: [(new: Int, old: Int)] = [(-1, -1)]
        var next = 0
        for (offset, line) in new.enumerated() {
            guard let candidates = positions[line] else { continue }
            // The first candidate that is not before `next`.
            var low = 0
            var high = candidates.count
            while low < high {
                let middle = (low + high) / 2
                if candidates[middle] < next { low = middle + 1 } else { high = middle }
            }
            guard low < candidates.count else { continue }
            matched[offset] = candidates[low]
            anchors.append((offset, candidates[low]))
            next = candidates[low] + 1
        }
        anchors.append((new.count, old.count))
        for (before, after) in zip(anchors, anchors.dropFirst()) {
            let count = min(after.new - before.new - 1, after.old - before.old - 1)
            if count > 0 { for step in 1...count { matched[before.new + step] = before.old + step } }
        }
        return matched
    }
}
