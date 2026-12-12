import EditorKit
import Foundation
import SharedUI
import SwiftUI

/// The status bar over the whole width of the window (docs/09), 26 pt: on the left the vault switcher, the state
/// of synchronization and of saving, on the right the facts about the open note (the format, the number of words,
/// the line and column of the cursor) and the switch of the light and dark appearance.
struct WindowStatusBar: View {
    static let height: CGFloat = 26

    let session: VaultSession
    let model: AppModel
    @Environment(\.chrome) private var chrome
    @State private var words = 0

    /// The note whose facts the bar shows: not while a view, an attachment or the tasks cover it.
    private var note: OpenNote? {
        session.openAttachmentPath == nil && session.taskView == nil && session.openView == nil ? session.openNote : nil
    }

    var body: some View {
        HStack(spacing: 12) {
            VaultPicker(session: session, model: model)
            SyncPill(service: session.sync)
            if let note { SaveStatusView(status: note.status) }
            Spacer(minLength: 0)
            if let note {
                Text(verbatim: "Markdown")
                Text("\(words) words")
                // The editor does not report moves of the cursor, so the position is read a few times a second.
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    let position = Self.position(in: note.text, at: note.editor.selection.location)
                    Text("Ln \(position.line), Col \(position.column)")
                }
            }
            AppearanceToggle()
        }
        .chromeFont(11.5)
        .foregroundStyle(chrome.muted)
        .monospacedDigit()
        .padding(.horizontal, 8)
        .frame(height: Self.height)
        .background(chrome.chrome)
        .overlay(alignment: .top) { chrome.hairline.frame(height: 1) }
        .task(id: note?.text) {
            guard let text = note?.text else { return }
            // Typing does not count words on every key: the number follows after a short pause.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            words = await Task.detached(priority: .utility) { Self.wordCount(text) }.value
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Status Bar"))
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

/// The icon that switches the window between the light and the dark appearance.
private struct AppearanceToggle: View {
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    var body: some View {
        let dark = colorScheme == .dark
        Button {
            appearance.setMode(dark ? .light : .dark)
        } label: {
            Image(systemName: dark ? "sun.max" : "moon")
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(hovering ? chrome.text : chrome.muted)
                .frame(width: 22, height: 20)
                .background(RoundedRectangle(cornerRadius: 5).fill(hovering ? chrome.hover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(dark ? Text("Switch to the light appearance") : Text("Switch to the dark appearance"))
        .accessibilityLabel(dark ? Text("Switch to the light appearance") : Text("Switch to the dark appearance"))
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
