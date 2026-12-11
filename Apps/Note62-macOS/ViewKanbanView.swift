import SharedUI
import SwiftUI
import ViewsKit

/// A board of notes or tasks (docs/18). A card dropped on another lane changes the state, the tag or the
/// property of the lane in the file.
struct ViewKanbanView: View {
    let session: VaultSession
    let model: ViewPanelModel
    let board: KanbanBoard

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(Array(board.lanes.enumerated()), id: \.offset) { _, lane in
                    LaneView(session: session, model: model, board: board, lane: lane)
                }
            }
            .padding(16)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay {
            if board.cardCount == 0 {
                ContentUnavailableView(
                    "No cards", systemImage: "rectangle.split.3x1",
                    description: Text("Change the source, the filter or the lanes in the definition of the view."))
            }
        }
    }
}

private struct LaneView: View {
    let session: VaultSession
    let model: ViewPanelModel
    let board: KanbanBoard
    let lane: KanbanLane

    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(ViewText.lane(lane.id, by: board.layout.by))
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(lane.limit.map { "\(lane.cards.count) / \($0)" } ?? "\(lane.cards.count)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(lane.isOverLimit ? Color.red : .secondary)
                    .help(lane.isOverLimit ? Text("More cards than the limit of the lane.") : Text(""))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(lane.cards, id: \.id) { card in
                        CardView(card: card)
                            .onTapGesture { session.open(card.notePath, line: card.line) }
                            .draggable(ViewDragItem(id: card.id))
                    }
                }
            }
            .frame(minHeight: 80)
        }
        .padding(10)
        .frame(width: 260)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(isTargeted ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(lane.isOverLimit ? Color.red.opacity(0.6) : (isTargeted ? Color.accentColor : .clear))
        )
        .dropDestination(for: ViewDragItem.self) { items, _ in
            guard let item = items.first else { return false }
            Task { await model.moveCard(item.id, toLane: lane.id) }
            return true
        } isTargeted: {
            isTargeted = $0
        }
    }
}

private struct CardView: View {
    let card: KanbanCard

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(card.title)
                .font(.body.weight(.medium))
                .strikethrough(card.taskState == .done || card.taskState == .cancelled)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                if let due = card.due { chip(Text(due.day.description), tint: .accentColor) }
                if let priority = card.priority {
                    Text(priority.token).font(.caption.weight(.bold)).foregroundStyle(.orange)
                }
                ForEach(card.tags, id: \.self) { tag in
                    Text("#" + tag).font(.caption).foregroundStyle(.secondary)
                }
            }
            if card.line != nil {
                Text(card.notePath).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(10)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }

    private func chip(_ text: Text, tint: Color) -> some View {
        text.font(.caption.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .background(tint.opacity(0.12), in: Capsule())
    }
}
