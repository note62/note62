import Foundation

public enum DiffKind: Sendable, Hashable {
    case same
    case added
    case removed
}

public struct DiffLine: Sendable, Hashable {
    public var kind: DiffKind
    public var text: String
}

/// A line diff of two texts (for the card "Návrh úpravy"). Common lines at the start and the end are cut off, the
/// middle is compared with the longest common subsequence. A middle that would need too much memory is shown as
/// one removed and one added block.
public enum LineDiff {
    /// The largest table of the comparison (cells).
    static let maxCells = 4_000_000

    public static func compute(old: String, new: String) -> [DiffLine] {
        let a = lines(old)
        let b = lines(new)
        var start = 0
        while start < a.count, start < b.count, a[start] == b[start] { start += 1 }
        var endA = a.count
        var endB = b.count
        while endA > start, endB > start, a[endA - 1] == b[endB - 1] {
            endA -= 1
            endB -= 1
        }
        var result = a[..<start].map { DiffLine(kind: .same, text: $0) }
        result += middle(Array(a[start..<endA]), Array(b[start..<endB]))
        result += a[endA...].map { DiffLine(kind: .same, text: $0) }
        return result
    }

    private static func lines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var parts = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if parts.last == "" { parts.removeLast() }
        return parts
    }

    private static func middle(_ a: [String], _ b: [String]) -> [DiffLine] {
        if a.isEmpty { return b.map { DiffLine(kind: .added, text: $0) } }
        if b.isEmpty { return a.map { DiffLine(kind: .removed, text: $0) } }
        guard (a.count + 1) * (b.count + 1) <= maxCells else {
            return a.map { DiffLine(kind: .removed, text: $0) } + b.map { DiffLine(kind: .added, text: $0) }
        }
        // lcs[i][j]: the length of the common subsequence of a[i...] and b[j...].
        let width = b.count + 1
        var lcs = [UInt32](repeating: 0, count: (a.count + 1) * width)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                lcs[i * width + j] =
                    a[i] == b[j]
                    ? lcs[(i + 1) * width + j + 1] + 1 : max(lcs[(i + 1) * width + j], lcs[i * width + j + 1])
            }
        }
        var result: [DiffLine] = []
        var i = 0
        var j = 0
        while i < a.count, j < b.count {
            if a[i] == b[j] {
                result.append(DiffLine(kind: .same, text: a[i]))
                i += 1
                j += 1
            } else if lcs[(i + 1) * width + j] >= lcs[i * width + j + 1] {
                result.append(DiffLine(kind: .removed, text: a[i]))
                i += 1
            } else {
                result.append(DiffLine(kind: .added, text: b[j]))
                j += 1
            }
        }
        while i < a.count {
            result.append(DiffLine(kind: .removed, text: a[i]))
            i += 1
        }
        while j < b.count {
            result.append(DiffLine(kind: .added, text: b[j]))
            j += 1
        }
        return result
    }
}
