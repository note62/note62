import SharedUI
import SwiftUI

// The answer of the agent drawn as blocks (docs/09): paragraphs, headings, bullet and numbered lists (nested) and
// code and tables. The blocks come from `AgentMarkdown.blocks`; the text inside a block is inline Markdown.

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
        case .table(let table):
            AgentMarkdownTableView(table: table)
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

/// A table as a grid with thin lines and a highlighted header; a wide one scrolls sideways inside the message.
private struct AgentMarkdownTableView: View {
    let table: AgentMarkdownTable
    @Environment(\.chrome) private var chrome

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(table.header.enumerated()), id: \.offset) { column, text in
                        cell(text, column: column, isHeader: true)
                    }
                }
                ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { column, text in
                            cell(text, column: column, isHeader: false)
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .overlay(Rectangle().strokeBorder(chrome.border, lineWidth: 1))
        }
    }

    private func cell(_ text: String, column: Int, isHeader: Bool) -> some View {
        let alignment = column < table.alignments.count ? table.alignments[column] : .leading
        let frame: Alignment = alignment == .trailing ? .trailing : alignment == .center ? .center : .leading
        let rendered = AgentMarkdown.inline(text)
        // The header cell is the "border" tint over the panel: its text has the color worked out for that.
        let palette = isHeader ? chrome.onTint(.border) : chrome
        return Text(rendered)
            .chromeFont(12.5, isHeader ? .semibold : .regular)
            .foregroundStyle(palette.text)
            .textSelection(.enabled)
            .multilineTextAlignment(alignment == .trailing ? .trailing : alignment == .center ? .center : .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            // A long text wraps at a fixed width (a horizontal scroll view offers an unlimited one).
            .frame(width: rendered.characters.count > 40 ? 280 : nil, alignment: frame)
            // Every cell fills the height of its row, so the lines and the header background reach the whole row.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: frame)
            .background { if isHeader { Color.clear.tintedSurface(in: Rectangle(), .border) } }
            // Only the lines below and right of a cell: the neighbours draw the rest, so no line is doubled.
            .overlay(alignment: .bottom) { Rectangle().fill(chrome.border.opacity(0.7)).frame(height: 0.5) }
            .overlay(alignment: .trailing) { Rectangle().fill(chrome.border.opacity(0.7)).frame(width: 0.5) }
    }
}
