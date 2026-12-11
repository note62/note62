import SharedUI
import SwiftUI

/// The tabs of the right panel (docs/09). Properties come with their own task.
enum InspectorTab: String, CaseIterable, Identifiable {
    case agent
    case backlinks
    case outline

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .agent: "Agent"
        case .backlinks: "Backlinks"
        case .outline: "Outline"
        }
    }
}

extension InspectorTab {
    /// ⇧⌘A and ⌥⌘O: shows the panel on this tab, or hides it when it shows this tab already.
    func toggle(visible: Binding<Bool>, current: Binding<InspectorTab>) {
        if visible.wrappedValue && current.wrappedValue == self {
            visible.wrappedValue = false
        } else {
            current.wrappedValue = self
            visible.wrappedValue = true
        }
    }
}

extension FocusedValues {
    @Entry var inspectorTab: Binding<InspectorTab>?
}

/// The right panel: a switch between its tabs and the tab itself.
struct InspectorPanel: View {
    let session: VaultSession
    let agent: AgentPanelModel?
    @Binding var tab: InspectorTab
    let mode: ViewMode
    let host: PreviewHost
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Picker("Panel", selection: $tab) {
                    ForEach(InspectorTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 12)
            }
            .frame(maxWidth: .infinity)
            .frame(height: WindowChrome.barHeight)
            .background { WindowDragArea() }
            .overlay(alignment: .bottom) { chrome.hairline.frame(height: 1) }
            switch tab {
            case .agent:
                if let agent {
                    AgentPanelView(model: agent, session: session)
                } else {
                    Spacer()
                }
            case .backlinks:
                BacklinksPanel(session: session)
            case .outline:
                OutlinePanel(session: session, mode: mode, host: host)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(chrome.chrome.opacity(0.5).background(chrome.background))
    }
}

/// Outline of the open note: its headings, a click scrolls the editor and the preview to the heading, the
/// section the caret is in is highlighted.
struct OutlinePanel: View {
    let session: VaultSession
    let mode: ViewMode
    let host: PreviewHost
    @State private var outline = OutlineModel()

    var body: some View {
        Group {
            if let note = session.openNote {
                if outline.items.isEmpty {
                    ContentUnavailableView(
                        "No headings",
                        systemImage: "list.bullet.indent",
                        description: Text("Headings of the note show up here."))
                } else {
                    list(note: note)
                }
            } else {
                ContentUnavailableView(
                    "No note selected",
                    systemImage: "doc.text",
                    description: Text("Pick a note in the sidebar."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            List(outline.items) { item in
                Button {
                    jump(to: item, in: note)
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(item == current ? Color.accentColor : .clear)
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                        Text(item.title)
                            .lineLimit(2)
                            .fontWeight(item == current ? .semibold : .regular)
                            .font(item.level == base ? .body : .callout)
                    }
                    .padding(.leading, CGFloat(max(0, item.level - base)) * 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .id(item.id)
                .accessibilityAddTraits(item == current ? .isSelected : [])
                .accessibilityLabel(Text(item.title))
            }
            .listStyle(.sidebar)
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
