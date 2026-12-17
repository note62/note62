import AgentKit
import Foundation

/// One line of the comparison of a note with an earlier version: a line, or a run of unchanged lines left out.
public struct HistoryDiffRow: Sendable, Equatable, Identifiable {
    public enum Content: Sendable, Equatable {
        case line(DiffKind, String)
        /// This many unchanged lines are not shown.
        case skipped(Int)
        /// The earlier version ends without a line break and the note has one.
        case versionLacksFinalBreak
        /// The note ends without a line break and the earlier version has one.
        case noteLacksFinalBreak
    }

    public let id: Int
    public let content: Content
}

/// The comparison of an earlier version with the current text of a note, as the history shows it: the changed lines
/// with a few unchanged ones around them, long unchanged runs folded (the diff itself is ``LineDiff``).
public enum HistoryDiff {
    /// How many unchanged lines stay around a change.
    public static let context = 2
    /// A text with more lines than this is not compared (the diff takes a table of the two sizes).
    public static let maxLines = 20_000

    /// `nil` when the texts are equal. `old` is the earlier version, `new` the current text: a removed line is in
    /// the version only, an added one is in the note only.
    public static func rows(old: String, new: String, context: Int = HistoryDiff.context) -> [HistoryDiffRow]? {
        guard old != new else { return nil }
        let lines = LineDiff.compute(old: old, new: new)
        // `LineDiff` leaves the end of the last line out, so a lone difference in the final line break is a row of its own.
        let finalBreak: HistoryDiffRow.Content? =
            old.hasSuffix("\n") == new.hasSuffix("\n")
            ? nil : (new.hasSuffix("\n") ? .versionLacksFinalBreak : .noteLacksFinalBreak)
        guard lines.contains(where: { $0.kind != .same }) else {
            return finalBreak.map { [HistoryDiffRow(id: 0, content: $0)] }
        }
        var keep = [Bool](repeating: false, count: lines.count)
        for (index, line) in lines.enumerated() where line.kind != .same {
            for near in max(0, index - context)...min(lines.count - 1, index + context) { keep[near] = true }
        }
        var rows: [HistoryDiffRow] = []
        var skipped = 0
        func flush() {
            guard skipped > 0 else { return }
            rows.append(HistoryDiffRow(id: rows.count, content: .skipped(skipped)))
            skipped = 0
        }
        for (index, line) in lines.enumerated() {
            if keep[index] {
                flush()
                rows.append(HistoryDiffRow(id: rows.count, content: .line(line.kind, line.text)))
            } else {
                skipped += 1
            }
        }
        flush()
        if let finalBreak { rows.append(HistoryDiffRow(id: rows.count, content: finalBreak)) }
        return rows
    }

    /// A text with more than this many bytes is not compared (the same limit as for a version read from Git).
    public static let maxBytes = 2_000_000

    /// True when a text is too long to compare: more bytes or more lines than the limits.
    public static func isTooLong(_ text: String) -> Bool {
        text.utf8.count > maxBytes || text.utf8.reduce(into: 0) { if $1 == 0x0A { $0 += 1 } } > maxLines
    }
}
