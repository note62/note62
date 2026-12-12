import SharedUI
import SwiftUI

/// The Info tab (docs/09): where the note is, when it was made and changed, how big it is and whether it is
/// encrypted.
struct InfoPanel: View {
    let session: VaultSession
    @State private var info: NoteInfo?
    @State private var counts = TextCounts()
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Info")
            if let note = session.openNote, let info {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        row("Path", Text(verbatim: info.path))
                        row("Created", date(info.created))
                        row("Modified", date(info.modified))
                        row("Size", size(info.size))
                        row("Words", Text(verbatim: counts.words.formatted()))
                        row("Characters", Text(verbatim: counts.characters.formatted()))
                        row("Lines", Text(verbatim: counts.lines.formatted()))
                        row("Encryption", encryption(info))
                    }
                    .padding(.vertical, 4)
                }
                .task(id: note.text) {
                    let text = note.text
                    try? await Task.sleep(for: .milliseconds(200))
                    guard !Task.isCancelled else { return }
                    counts = await Task.detached(priority: .utility) { Self.counts(of: text) }.value
                }
            } else {
                PanelEmpty(symbol: "doc.text", title: "No note selected", text: "Pick a note in the sidebar.")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The dates and the size are read again when the note was saved.
        .task(id: "\(session.openNote?.path ?? "")|\(String(describing: session.openNote?.status))") {
            info = session.openNote.map { session.noteInfo(for: $0.path) }
        }
    }

    private func row(_ title: LocalizedStringKey, _ value: Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).foregroundStyle(chrome.muted).frame(width: 78, alignment: .leading)
            value.foregroundStyle(chrome.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
        .chromeFont(12)
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private func date(_ value: Date?) -> Text {
        guard let value else { return Text("Unknown") }
        return Text(value, format: .dateTime.day().month().year().hour().minute())
    }

    private func size(_ bytes: Int64?) -> Text {
        guard let bytes else { return Text("Unknown") }
        return Text(verbatim: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
    }

    private func encryption(_ info: NoteInfo) -> Text {
        guard info.isEncrypted else { return Text("Not encrypted") }
        return session.locks.state == .unlocked ? Text("Encrypted, unlocked") : Text("Encrypted")
    }

    nonisolated static func counts(of text: String) -> TextCounts {
        let lines = text.isEmpty ? 0 : text.split(separator: "\n", omittingEmptySubsequences: false).count
        return TextCounts(words: text.split(whereSeparator: \.isWhitespace).count, characters: text.count, lines: lines)
    }
}

/// The sizes of the text of a note.
struct TextCounts: Equatable, Sendable {
    var words = 0
    var characters = 0
    var lines = 0
}
