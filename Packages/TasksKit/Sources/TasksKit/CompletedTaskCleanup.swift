import Foundation

/// Deleting the completed and cancelled tasks of a note (docs/07, "Smazání hotových a zrušených úkolů", #1097).
///
/// A completed (`[x]`) or cancelled (`[-]`) task goes together with its list item: its subtasks and its nested and
/// lazy continuation lines. One that has an unfinished task anywhere under it (open, in progress or postponed) stays
/// with its whole subtree, nothing under it is deleted; under an unfinished task the completed subtasks go. Tasks are found
/// as `TaskItem.parseAll` finds them, so code blocks, the frontmatter and comments are untouched, and every other
/// character of the note stays as it is.
public struct CompletedTaskCleanup: Sendable, Equatable {
    /// The number of completed and cancelled tasks deleted (nested ones included), the count of the confirmation.
    public let count: Int
    /// The deleted parts of the original text as UTF-16 ranges, in ascending order and apart (neighbouring lines are
    /// one range): whole lines with their line endings (the last line of a note without a final line break takes the
    /// line break before it).
    public let ranges: [NSRange]
    /// The text of the note without them.
    public let text: String

    /// The cleanup of `text`, or nil when it has no completed or cancelled task to delete.
    public static func make(in text: String) -> CompletedTaskCleanup? {
        let lines = splitLines(text)
        let scan = TaskItem.scanDocument(lines)
        let tasks = scan.tasks
        let finished = tasks.map { $0.state == .done || $0.state == .cancelled }
        // A task with an unfinished task under it is kept: mark the ancestors of every unfinished one.
        var keeps = [Bool](repeating: false, count: tasks.count)
        for index in tasks.indices where !finished[index] {
            var parent = tasks[index].parentIndex
            while let current = parent, !keeps[current] {
                keeps[current] = true
                parent = tasks[current].parentIndex
            }
        }
        var deleted = [Bool](repeating: false, count: tasks.count)
        // Under a completed or cancelled task that is kept nothing is deleted; under a kept open one it may be.
        var untouched = [Bool](repeating: false, count: tasks.count)
        var blocks: [ClosedRange<Int>] = []
        for index in tasks.indices {
            let parent = tasks[index].parentIndex
            let parentDeleted = parent.map { deleted[$0] } ?? false
            let parentUntouched = parent.map { untouched[$0] } ?? false
            // A task whose item leaves a comment open (`- [x] a %%` with the comment going on below the item) stays:
            // deleting its lines would move the comments after it.
            let leavesOpen = scan.openAfter.contains(scan.lastLines[index])
            untouched[index] = parentUntouched || (finished[index] && (keeps[index] || leavesOpen))
            deleted[index] = parentDeleted || (finished[index] && !keeps[index] && !leavesOpen && !parentUntouched)
            guard deleted[index], !parentDeleted else { continue }
            let block = tasks[index].lineNumber...scan.lastLines[index]
            // Neighbouring blocks are one, so a block at the end of the note can take the line break before it.
            if let last = blocks.last, last.upperBound + 1 == block.lowerBound {
                blocks[blocks.count - 1] = last.lowerBound...block.upperBound
            } else {
                blocks.append(block)
            }
        }
        let count = tasks.indices.filter { deleted[$0] && finished[$0] }.count
        guard count > 0 else { return nil }
        return CompletedTaskCleanup(count: count, ranges: ranges(of: blocks, in: lines), text: text)
    }

    private init(count: Int, ranges: [NSRange], text: String) {
        self.count = count
        self.ranges = ranges
        let source = text as NSString
        var kept = ""
        var location = 0
        for range in ranges {
            kept += source.substring(with: NSRange(location: location, length: range.location - location))
            location = NSMaxRange(range)
        }
        kept += source.substring(from: location)
        self.text = kept
    }

    /// The UTF-16 ranges of whole lines of `blocks` (ascending, not overlapping).
    private static func ranges(of blocks: [ClosedRange<Int>], in lines: [SourceLine]) -> [NSRange] {
        var starts = [0]
        for line in lines {
            let length = String(String.UnicodeScalarView(line.content)).utf16.count + line.ending.utf16.count
            starts.append(starts[starts.count - 1] + length)
        }
        return blocks.map { block in
            var start = starts[block.lowerBound]
            // The note ends inside the block without a line break: the line break before it goes too, so the note
            // still ends without one.
            if block.upperBound == lines.count - 1, lines[block.upperBound].ending.isEmpty, block.lowerBound > 0 {
                start -= lines[block.lowerBound - 1].ending.utf16.count
            }
            return NSRange(location: start, length: starts[block.upperBound + 1] - start)
        }
    }
}
