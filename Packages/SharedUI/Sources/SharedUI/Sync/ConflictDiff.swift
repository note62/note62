import AgentKit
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

/// The side-by-side comparison for the conflict window. The lines come from ``LineDiff`` (the same diff as the card
/// of an agent proposal); here the removed and added runs between common lines are put side by side.
public enum ConflictDiff {
    public static func rows(mine: String, remote: String) -> [ConflictDiffRow] {
        var rows: [ConflictDiffRow] = []
        var removed: [String] = []
        var added: [String] = []
        func append(_ kind: ConflictDiffRow.Kind, _ left: String?, _ right: String?) {
            rows.append(ConflictDiffRow(id: rows.count, kind: kind, mine: left, remote: right))
        }
        func flush() {
            for index in 0..<max(removed.count, added.count) {
                let left = index < removed.count ? removed[index] : nil
                let right = index < added.count ? added[index] : nil
                append(left == nil ? .onlyRemote : right == nil ? .onlyMine : .changed, left, right)
            }
            removed = []
            added = []
        }
        for line in LineDiff.compute(old: mine, new: remote) {
            switch line.kind {
            case .removed: removed.append(line.text)
            case .added: added.append(line.text)
            case .same:
                flush()
                append(.same, line.text, line.text)
            }
        }
        flush()
        return rows
    }
}
