import Foundation

/// Three-way merge of text by lines (diff3), byte exact: lines are compared as bytes, line endings are kept.
public enum Diff3 {
    public enum Result: Equatable, Sendable {
        /// The changes do not overlap (or both sides made the same change).
        case merged(Data)
        /// At least one region was changed differently on both sides, or the input is too big to compare.
        case conflict
    }

    /// Longest common subsequence tables above this many cells are not built (memory); the merge then reports a
    /// conflict, which is always safe.
    static let maximumComparisonCells = 4_000_000

    /// Merges `local` and `remote` against their common ancestor `base`.
    public static func merge(base: Data, local: Data, remote: Data) -> Result {
        if local == remote { return .merged(local) }
        if base == local { return .merged(remote) }
        if base == remote { return .merged(local) }
        let baseLines = lines(base)
        let localLines = lines(local)
        let remoteLines = lines(remote)
        guard let localMatch = matches(baseLines, localLines),
            let remoteMatch = matches(baseLines, remoteLines)
        else { return .conflict }

        // Stable points: base lines that both sides kept. Between two of them lie independent regions.
        var output: [[UInt8]] = []
        var baseIndex = 0
        var localIndex = 0
        var remoteIndex = 0
        func emit(_ baseEnd: Int, _ localEnd: Int, _ remoteEnd: Int) -> Bool {
            let baseRegion = Array(baseLines[baseIndex..<baseEnd])
            let localRegion = Array(localLines[localIndex..<localEnd])
            let remoteRegion = Array(remoteLines[remoteIndex..<remoteEnd])
            baseIndex = baseEnd
            localIndex = localEnd
            remoteIndex = remoteEnd
            if localRegion == baseRegion {
                output.append(contentsOf: remoteRegion)
            } else if remoteRegion == baseRegion || remoteRegion == localRegion {
                output.append(contentsOf: localRegion)
            } else {
                return false
            }
            return true
        }
        for index in 0..<baseLines.count {
            guard let inLocal = localMatch[index], let inRemote = remoteMatch[index] else { continue }
            guard emit(index, inLocal, inRemote) else { return .conflict }
            output.append(baseLines[index])
            baseIndex = index + 1
            localIndex = inLocal + 1
            remoteIndex = inRemote + 1
        }
        guard emit(baseLines.count, localLines.count, remoteLines.count) else { return .conflict }
        return .merged(Data(output.joined()))
    }

    /// Splits into lines, each keeping its `\n`; a last line without newline is a line of its own.
    static func lines(_ data: Data) -> [[UInt8]] {
        var result: [[UInt8]] = []
        var current: [UInt8] = []
        for byte in data {
            current.append(byte)
            if byte == 0x0A {
                result.append(current)
                current = []
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// For every line of `base` the index of its partner in `other` in a longest common subsequence, or `nil`.
    /// Returns `nil` for the whole result when the comparison would be too big.
    static func matches(_ base: [[UInt8]], _ other: [[UInt8]]) -> [Int?]? {
        var result = [Int?](repeating: nil, count: base.count)
        var prefix = 0
        while prefix < base.count, prefix < other.count, base[prefix] == other[prefix] {
            result[prefix] = prefix
            prefix += 1
        }
        var suffix = 0
        func sameFromEnd(_ offset: Int) -> Bool {
            offset < base.count - prefix && offset < other.count - prefix
                && base[base.count - 1 - offset] == other[other.count - 1 - offset]
        }
        while sameFromEnd(suffix) {
            result[base.count - 1 - suffix] = other.count - 1 - suffix
            suffix += 1
        }
        let rows = base.count - prefix - suffix
        let columns = other.count - prefix - suffix
        guard rows > 0, columns > 0 else { return result }
        guard (rows + 1) * (columns + 1) <= maximumComparisonCells else { return nil }

        // Standard table of suffix LCS lengths, then a walk from the start.
        let width = columns + 1
        var table = [UInt32](repeating: 0, count: (rows + 1) * width)
        for row in stride(from: rows - 1, through: 0, by: -1) {
            for column in stride(from: columns - 1, through: 0, by: -1) {
                if base[prefix + row] == other[prefix + column] {
                    table[row * width + column] = table[(row + 1) * width + column + 1] + 1
                } else {
                    table[row * width + column] = max(
                        table[(row + 1) * width + column], table[row * width + column + 1])
                }
            }
        }
        var row = 0
        var column = 0
        while row < rows, column < columns {
            if base[prefix + row] == other[prefix + column] {
                result[prefix + row] = prefix + column
                row += 1
                column += 1
            } else if table[(row + 1) * width + column] >= table[row * width + column + 1] {
                row += 1
            } else {
                column += 1
            }
        }
        return result
    }
}
