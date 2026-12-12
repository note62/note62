import SharedUI
import SwiftUI

/// Outline of the open note (docs/09): a compact tree of its headings, indented by level. A click scrolls the
/// editor and the preview to the heading, the section the caret is in is highlighted.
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
                    Text(verbatim: String(outline.items.count)).chromeFont(11).foregroundStyle(chrome.muted)
                }
            }
            Group {
                if let note = session.openNote {
                    if outline.items.isEmpty {
                        PanelEmpty(
                            symbol: "list.bullet.indent", title: "No headings",
                            text: "Headings of the note show up here.")
                    } else {
                        list(note: note)
                    }
                } else {
                    PanelEmpty(symbol: "doc.text", title: "No note selected", text: "Pick a note in the sidebar.")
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
        .onDisappear { host.onVisibleLine = nil }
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

    /// The caret is not observable, so the current section is read from it a few times a second while the
    /// outline is visible and the editor is.
    private func followCaret() async {
        while !Task.isCancelled {
            if mode != .preview, let note = session.openNote {
                let line = note.caretLine
                if line != outline.currentLine { outline.currentLine = line }
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// In the preview mode the section follows the scrolling of the preview.
    private func bindHost() {
        let isPreview = mode == .preview
        host.onVisibleLine = { line in if isPreview { outline.currentLine = line } }
    }

    private func jump(to item: OutlineItem, in note: OpenNote) {
        outline.currentLine = item.line
        note.editor.reveal(line: item.line)
        if mode != .editor { host.controller.scroll(toLine: Double(item.line)) }
    }
}
