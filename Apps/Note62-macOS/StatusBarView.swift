import EditorKit
import Foundation
import SharedUI
import SwiftUI

/// The status bar under the editor (docs/09), 30 pt: the format, the number of words, the line and column of the
/// cursor and the state of saving.
struct StatusBarView: View {
    static let height: CGFloat = 30

    let note: OpenNote
    @Environment(\.chrome) private var chrome
    @State private var words = 0

    var body: some View {
        HStack(spacing: 18) {
            Text(verbatim: "Markdown")
            Text("\(words) words")
            // The editor does not report moves of the cursor, so the position is read a few times a second.
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let position = Self.position(in: note.text, at: note.editor.selection.location)
                Text("Ln \(position.line), Col \(position.column)")
            }
            Spacer(minLength: 0)
            SaveStatusView(status: note.status)
        }
        .font(.system(size: 11.5))
        .foregroundStyle(chrome.muted)
        .monospacedDigit()
        .padding(.horizontal, 18)
        .frame(height: Self.height)
        .background(chrome.background)
        .overlay(alignment: .top) { chrome.hairline.frame(height: 1) }
        .task(id: note.text) {
            let text = note.text
            // Typing does not count words on every key: the number follows after a short pause.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            words = await Task.detached(priority: .utility) { Self.wordCount(text) }.value
        }
        .accessibilityElement(children: .combine)
    }

    nonisolated static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    /// The 1-based line and column of an offset (UTF-16 units, like the editor counts them).
    nonisolated static func position(in text: String, at offset: Int) -> (line: Int, column: Int) {
        let string = text as NSString
        let location = min(max(offset, 0), string.length)
        var line = 1
        var lineStart = 0
        var searchFrom = 0
        while searchFrom < location {
            let newline = string.range(
                of: "\n", options: [], range: NSRange(location: searchFrom, length: location - searchFrom))
            guard newline.location != NSNotFound else { break }
            line += 1
            lineStart = NSMaxRange(newline)
            searchFrom = lineStart
        }
        return (line, location - lineStart + 1)
    }
}

/// Saving state (the text "Saved" while everything is written).
struct SaveStatusView: View {
    let status: SaveStatus?
    @Environment(\.chrome) private var chrome

    var body: some View {
        switch status {
        case .unsaved, .saving:
            Text("Saving…")
        case .failed(let message):
            Label("Not saved", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(chrome.danger)
                .help(message)
        case .saved:
            Text("Saved")
        case .none:
            EmptyView()
        }
    }
}
