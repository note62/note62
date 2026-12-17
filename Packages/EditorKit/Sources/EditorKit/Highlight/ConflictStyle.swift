import Foundation
import MarkdownKit

/// The styles of the conflict markers Git left in a note and of the sides between them (docs/03). They are drawn on
/// top of the styles of the Markdown tokens and use colors the theme already has, so every theme draws them.
extension TextStyle {
    /// A marker line (`<<<<<<<`, `|||||||`, `=======`, `>>>>>>>`).
    public static let conflictMarker: TextStyle = {
        var style = TextStyle()
        style.foreground = .syntaxKeyword
        style.bold = true
        return style
    }()

    /// Our side of a conflict (the lines of the current branch).
    public static let conflictOurs: TextStyle = {
        var style = TextStyle()
        style.background = .highlightBG
        return style
    }()

    /// The common ancestor of a `diff3` conflict.
    public static let conflictBase: TextStyle = {
        var style = TextStyle()
        style.background = .codeBG
        return style
    }()

    /// Their side of a conflict (the lines that came from the other branch).
    public static let conflictTheirs: TextStyle = {
        var style = TextStyle()
        style.background = .tagBG
        return style
    }()
}

/// Turns the conflicts of ``ConflictMarkers`` into styled runs.
public enum ConflictStylePlanner {
    /// The runs of `conflicts` inside `range` (UTF-16 offsets), in the order of the text.
    public static func runs(for conflicts: [MergeConflict], in range: Range<Int>) -> [StyleRun] {
        var result: [StyleRun] = []
        for conflict in conflicts {
            guard conflict.range.upperBound > range.lowerBound else { continue }
            guard conflict.range.lowerBound < range.upperBound else { break }
            func add(_ part: Range<Int>?, _ style: TextStyle) {
                guard let part else { return }
                let lower = max(part.lowerBound, range.lowerBound)
                let upper = min(part.upperBound, range.upperBound)
                if lower < upper { result.append(StyleRun(range: lower..<upper, style: style)) }
            }
            add(conflict.openMarker, .conflictMarker)
            add(conflict.ours, .conflictOurs)
            add(conflict.baseMarker, .conflictMarker)
            add(conflict.base, .conflictBase)
            add(conflict.separator, .conflictMarker)
            add(conflict.theirs, .conflictTheirs)
            add(conflict.closeMarker, .conflictMarker)
        }
        return result
    }
}
