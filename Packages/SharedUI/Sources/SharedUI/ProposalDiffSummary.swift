import AgentKit
import Foundation

/// The diff of a proposal as the card shows it: the changed lines with a little context around them, the
/// unchanged stretches in between folded into a gap row, and at most `maxRows` rows (docs/09, "Návrh úpravy").
public struct ProposalDiffSummary: Equatable, Sendable {
    public enum Row: Equatable, Sendable, Identifiable {
        case line(index: Int, DiffLine)
        /// `count` unchanged lines that are not shown.
        case gap(index: Int, count: Int)

        public var id: Int {
            switch self {
            case .line(let index, _), .gap(let index, _): index
            }
        }
    }

    public var rows: [Row]
    public var added: Int
    public var removed: Int
    /// Changed or context lines that did not fit into `maxRows`.
    public var omitted: Int

    public init(_ diff: [DiffLine], context: Int = 2, maxRows: Int = 40) {
        added = diff.count(where: { $0.kind == .added })
        removed = diff.count(where: { $0.kind == .removed })
        var keep = [Bool](repeating: false, count: diff.count)
        for (index, line) in diff.enumerated() where line.kind != .same {
            for near in max(0, index - context)...min(diff.count - 1, index + context) { keep[near] = true }
        }
        var rows: [Row] = []
        var shown = 0
        var omitted = 0
        var index = 0
        while index < diff.count {
            if keep[index] {
                if shown < maxRows {
                    rows.append(.line(index: index, diff[index]))
                    shown += 1
                } else {
                    omitted += 1
                }
                index += 1
            } else {
                var end = index
                while end < diff.count, !keep[end] { end += 1 }
                if shown < maxRows { rows.append(.gap(index: index, count: end - index)) }
                index = end
            }
        }
        self.rows = rows
        self.omitted = omitted
    }
}
