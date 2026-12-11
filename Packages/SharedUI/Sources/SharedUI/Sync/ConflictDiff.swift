import Foundation

/// One row of the side-by-side comparison of two versions of a note.
public struct ConflictDiffRow: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        /// The line is the same in both versions.
        case same
        /// The line differs (a changed line is the left and the right side on one row).
        case changed
        /// The line exists only in "mine".
        case onlyMine
        /// The line exists only in the remote version.
        case onlyRemote
    }

    public let id: Int
    public var kind: Kind
    public var mine: String?
    public var remote: String?
}

/// A line diff of two texts for the conflict window: common lines at both ends are cut off, the middle is
/// compared with the longest common subsequence and the removed and added runs are put side by side.
public enum ConflictDiff {
    /// The largest table of the comparison (cells); a bigger middle becomes one changed block.
    static let maxCells = 4_000_000

    private struct Entry {
        var kind: ConflictDiffRow.Kind
        var mine: String?
        var remote: String?

        init(_ kind: ConflictDiffRow.Kind, _ mine: String?, _ remote: String?) {
            self.kind = kind
            self.mine = mine
            self.remote = remote
        }
    }

    /// One step of the comparison: a line only in "mine", only in the remote version, or in both.
    private struct Step {
        var removed: String?
        var added: String?
        var same: Bool
    }

    public static func rows(mine: String, remote: String) -> [ConflictDiffRow] {
        let a = lines(mine)
        let b = lines(remote)
        var start = 0
        while start < a.count, start < b.count, a[start] == b[start] { start += 1 }
        var endA = a.count
        var endB = b.count
        while endA > start, endB > start, a[endA - 1] == b[endB - 1] {
            endA -= 1
            endB -= 1
        }
        var entries: [Entry] = a[..<start].map { Entry(.same, $0, $0) }
        entries += middle(Array(a[start..<endA]), Array(b[start..<endB]))
        entries += a[endA...].map { Entry(.same, $0, $0) }
        return entries.enumerated().map {
            ConflictDiffRow(id: $0.offset, kind: $0.element.kind, mine: $0.element.mine, remote: $0.element.remote)
        }
    }

    static func lines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var parts = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if parts.last == "" { parts.removeLast() }
        return parts
    }

    /// Removed and added lines between common lines: the runs are paired into changed rows, the rest stays alone.
    private static func middle(_ a: [String], _ b: [String]) -> [Entry] {
        var script: [Step] = []
        if a.isEmpty || b.isEmpty || (a.count + 1) * (b.count + 1) > maxCells {
            script =
                a.map { Step(removed: $0, added: nil, same: false) }
                + b.map { Step(removed: nil, added: $0, same: false) }
        } else {
            let width = b.count + 1
            var lcs = [UInt32](repeating: 0, count: (a.count + 1) * width)
            for i in stride(from: a.count - 1, through: 0, by: -1) {
                for j in stride(from: b.count - 1, through: 0, by: -1) {
                    lcs[i * width + j] =
                        a[i] == b[j]
                        ? lcs[(i + 1) * width + j + 1] + 1 : max(lcs[(i + 1) * width + j], lcs[i * width + j + 1])
                }
            }
            var i = 0
            var j = 0
            while i < a.count || j < b.count {
                if i < a.count, j < b.count, a[i] == b[j] {
                    script.append(Step(removed: a[i], added: b[j], same: true))
                    i += 1
                    j += 1
                } else if j >= b.count || (i < a.count && lcs[(i + 1) * width + j] >= lcs[i * width + j + 1]) {
                    script.append(Step(removed: a[i], added: nil, same: false))
                    i += 1
                } else {
                    script.append(Step(removed: nil, added: b[j], same: false))
                    j += 1
                }
            }
        }
        var result: [Entry] = []
        var removed: [String] = []
        var added: [String] = []
        func flush() {
            for index in 0..<max(removed.count, added.count) {
                let left = index < removed.count ? removed[index] : nil
                let right = index < added.count ? added[index] : nil
                result.append(Entry(left == nil ? .onlyRemote : right == nil ? .onlyMine : .changed, left, right))
            }
            removed = []
            added = []
        }
        for step in script {
            if step.same {
                flush()
                result.append(Entry(.same, step.removed, step.added))
            } else {
                if let line = step.removed { removed.append(line) }
                if let line = step.added { added.append(line) }
            }
        }
        flush()
        return result
    }
}
