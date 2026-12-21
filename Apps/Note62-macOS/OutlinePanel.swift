import EditorKit
import SharedUI
import SwiftUI
import TasksKit

/// Outline of the open note (docs/09): a compact tree of its headings, indented by level. A click scrolls the
/// editor and the preview to the heading, the section the caret is in (or the top of the scrolled editor) is highlighted.
struct OutlinePanel: View {
    let session: VaultSession
    let mode: ViewMode
    let host: PreviewHost
    @State private var outline = OutlineModel()
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Outline") {
                if !outline.items.isEmpty {
                    Text(verbatim: CountText.number(outline.items.count)).chromeFont(11).foregroundStyle(chrome.muted)
                }
            }
            Group {
                if let note = session.openNote, !session.showsNonNote {
                    if outline.items.isEmpty {
                        PanelEmpty(
                            symbol: .outline, title: "No headings",
                            text: "Headings of the note show up here.")
                    } else {
                        list(note: note)
                    }
                } else {
                    PanelNoNote(session: session)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: session.openNote?.text, initial: true) { outline.update(text: session.openNote?.text ?? "") }
        .onChange(of: session.openNote?.path) { outline.currentLine = 0 }
        // The loop reads `mode` of the value it started with: it starts again when the view mode changes.
        .task(id: "\(session.openNote?.path ?? "")|\(mode.rawValue)") { await followCaret() }
        .onAppear(perform: bindHost)
        .onChange(of: mode) { bindHost() }
        .onDisappear {
            host.onVisibleLine = nil
            host.onEditorScroll = nil
        }
    }

    private func list(note: OpenNote) -> some View {
        let current = outline.current
        let base = outline.baseLevel
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(outline.items) { item in
                        let isCurrent = item == current
                        Button {
                            jump(to: item, in: note)
                        } label: {
                            Text(item.title)
                                .lineLimit(2)
                                .chromeFont(
                                    item.level == base ? 12.5 : 12,
                                    isCurrent || item.level == base ? .semibold : .regular
                                )
                                .foregroundStyle(
                                    isCurrent ? chrome.accentText : (item.level == base ? chrome.text : chrome.muted)
                                )
                                .padding(.leading, CGFloat(max(0, item.level - base)) * 12)
                                .padding(.vertical, 3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .panelRow(isSelected: isCurrent)
                        }
                        .buttonStyle(.plain)
                        .id(item.id)
                        .accessibilityAddTraits(isCurrent ? .isSelected : [])
                        .accessibilityLabel(Text(item.title))
                    }
                }
                .padding(.vertical, 4)
            }
            .onChange(of: current) {
                if let current { withAnimation { proxy.scrollTo(current.id) } }
            }
        }
    }

    /// The caret is not observable, so it is read a few times a second while the outline is visible and the editor
    /// is; the section changes when the caret moved (a scroll of the editor, which comes by `bindHost`, is not undone
    /// by the next reading). The last of the two moves decides.
    private func followCaret() async {
        var seen: Int?
        while !Task.isCancelled {
            if mode != .preview, let note = session.openNote {
                let location = note.editor.selection.location
                if location != seen {
                    seen = location
                    outline.follow(caretLine: note.caretLine.value, location: location)
                }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// The section follows the scrolling of the preview (in the modes that show it) and of the editor (its first
    /// visible line, in the modes that show it); the last move decides.
    private func bindHost() {
        let showsPreview = mode != .editor
        host.onVisibleLine = { line in if showsPreview { outline.follow(previewLine: line) } }
        host.onEditorScroll =
            mode == .preview
            ? nil
            : { [weak session] top in
                outline.follow(topLine: top, caretLocation: session?.openNote?.editor.selection.location)
            }
    }

    private func jump(to item: OutlineItem, in note: OpenNote) {
        outline.jump(to: item.line)
        note.editor.reveal(line: EditorLine(item.line))
        if mode != .editor { host.controller.scroll(toLine: Double(item.line)) }
    }
}
