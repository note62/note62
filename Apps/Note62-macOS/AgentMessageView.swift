import SharedUI
import SwiftUI

// The answer of the agent drawn as blocks (docs/09): paragraphs, headings, bullet and numbered lists (nested) and
// code. The blocks come from `AgentMarkdown.blocks`; the text inside a block is inline Markdown.

struct AgentMessageView: View {
    let text: String

    var body: some View {
        AgentMarkdownBlocksView(blocks: AgentMarkdown.blocks(text), spacing: 6)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AgentMarkdownBlocksView: View {
    let blocks: [AgentMarkdownBlock]
    let spacing: CGFloat
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                view(of: block)
            }
        }
    }

    @ViewBuilder private func view(of block: AgentMarkdownBlock) -> some View {
        switch block {
        case .paragraph(let text):
            inline(text)
        case .heading(let level, let text):
            Text(AgentMarkdown.inline(text))
                .chromeFont(level <= 2 ? 14 : 12.5, .semibold)
                .foregroundStyle(chrome.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .code(_, let text, _):
            // The block is the "border" tint over the panel: its text has the color worked out for that.
            let tinted = chrome.onTint(.border)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(tinted.text)
                    .textSelection(.enabled)
                    .padding(8)
            }
            .tintedSurface(in: Rectangle(), .border)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        case .list(let list):
            // A nested list is the same view: the type is erased to keep the opaque type from depending on itself.
            AnyView(AgentMarkdownListView(list: list))
        case .rule:
            Divider()
        }
    }

    private func inline(_ text: String) -> some View {
        Text(AgentMarkdown.inline(text))
            .chromeFont(12.5)
            .foregroundStyle(chrome.text)
            .lineSpacing(3)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AgentMarkdownListView: View {
    let list: AgentMarkdownList
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(list.items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(list.isOrdered ? "\(list.start + index)." : "•")
                        .chromeFont(12.5)
                        .foregroundStyle(chrome.muted)
                        .frame(minWidth: 14, alignment: .trailing)
                        .accessibilityHidden(list.isOrdered ? false : true)
                    VStack(alignment: .leading, spacing: 3) {
                        if !item.text.isEmpty {
                            Text(AgentMarkdown.inline(item.text))
                                .chromeFont(12.5)
                                .foregroundStyle(chrome.text)
                                .lineSpacing(3)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if !item.children.isEmpty {
                            AgentMarkdownBlocksView(blocks: item.children, spacing: 3)
                        }
                    }
                }
            }
        }
    }
}
