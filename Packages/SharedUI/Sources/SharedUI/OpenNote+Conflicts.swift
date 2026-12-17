import MarkdownKit
import SwiftUI

extension OpenNote {
    /// The conflicts Git left in the text (docs/03); none in a diagram source, which is not Markdown.
    public var mergeConflicts: [MergeConflict] {
        diagram == nil ? ConflictMarkers.scan(text) : []
    }
}

/// The strip above a note that has unresolved conflicts of Git: what it is, how many and a jump to the first one.
struct MergeConflictStrip: View {
    let note: OpenNote
    let palette: ThemePalette

    var body: some View {
        let conflicts = note.mergeConflicts
        if let first = conflicts.first {
            NoticeStrip(
                tone: .warning, message: "The note contains an unresolved conflict from Git",
                detail: Text("\(conflicts.count) conflicts"),
                actions: [NoticeStrip.Action(title: "Go to First") { note.editor.reveal(line: first.line) }],
                palette: palette)
        }
    }
}
