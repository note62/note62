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
                if session.openNote != nil, !session.showsNonNote {
                    if outline.items.isEmpty {
                        PanelEmpty(
                            symbol: .outline, title: "No headings",
                            text: "Headings of the note show up here.")
                    } else {
                        list
                    }
                } else {
                    PanelNoNote(session: session)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: session.openNote?.text, initial: true) { outline.update(text: session.openNote?.text ?? "") }
        .onChange(of: session.openNote?.path) { outline.currentLine = 0 }
        .modifier(CaretFollowing(session: session, mode: mode, outline: outline))
        .onAppear(perform: bindHost)
        .onChange(of: mode) { bindHost() }
        .onDisappear {
            host.onVisibleLine = nil
            host.onEditorScroll = nil
        }
    }

    private var list: some View {
        let current = outline.current
        let base = outline.baseLevel
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(outline.items) { item in
                        let isCurrent = item == current
                        Button {
                            jump(to: item)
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

    /// The section follows the scrolling of the preview (in the modes that show it) and of the editor (its first
    /// visible line, in the modes that show it); the last move decides.
    private func bindHost() {
        let showsPreview = mode != .editor
        host.onVisibleLine = { line in if showsPreview { outline.follow(previewLine: line) } }
        host.onEditorScroll =
            mode == .preview
            ? nil
            : { [weak session] top in
                outline.follow(topLine: top, caretLocation: session?.openNote?.cursor.selection.location)
            }
    }

    private func jump(to item: OutlineItem) {
        outline.jump(to: item.line)
        revealInNote(line: EditorLine(item.line), session: session, mode: mode, host: host)
    }
}

/// The section of the outline follows a move of the caret while the editor is shown; a scroll of the editor, which
/// comes by the host, is not undone before the next move. A modifier of its own, so a move renders nothing else.
private struct CaretFollowing: ViewModifier {
    let session: VaultSession
    let mode: ViewMode
    let outline: OutlineModel

    private struct Key: Equatable {
        let path: String
        let mode: ViewMode
        let location: Int
    }

    private var key: Key? {
        guard mode != .preview, let note = session.openNote else { return nil }
        return Key(path: note.path, mode: mode, location: note.cursor.selection.location)
    }

    func body(content: Content) -> some View {
        content.onChange(of: key, initial: true) {
            guard let key, let note = session.openNote else { return }
            outline.follow(caretLine: note.cursor.line - 1, location: key.location)
        }
    }
}
