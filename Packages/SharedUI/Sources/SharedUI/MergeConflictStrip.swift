import EditorKit
import MarkdownKit
import SwiftUI

/// The strip above a note that has unresolved conflicts of Git: what it is, how many and a jump to the first one.
/// The editor keeps the conflicts up to date as the text changes (`EditorSession.mergeConflicts`), so the strip
/// does not scan the note itself.
struct MergeConflictStrip: View {
    let note: OpenNote
    let palette: ThemePalette
    @State private var conflicts: [MergeConflict] = []

    var body: some View {
        // A stack and not a group: the handlers below stay on a view that is there while there is no conflict.
        VStack(spacing: 0) {
            if let first = conflicts.first {
                NoticeStrip(
                    tone: .warning, message: "The note contains an unresolved conflict from Git",
                    detail: Text("\(conflicts.count) conflicts"),
                    actions: [
                        NoticeStrip.Action(title: "Go to First") { note.editor.reveal(line: EditorLine(first.line)) }
                    ],
                    palette: palette)
            }
        }
        .onAppear {
            conflicts = note.editor.mergeConflicts
            note.editor.onMergeConflictsChange = { conflicts = $0 }
        }
        .onDisappear { note.editor.onMergeConflictsChange = nil }
    }
}
