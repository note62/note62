import SharedUI
import SwiftUI
import TasksKit
import ViewsKit

/// A board of notes or tasks: lanes scrolled sideways. A card moves by a long press and drag, by "Move to" in its
/// menu and by an accessibility action; all make the same edit of the file.
struct ViewBoardContent: View {
    let model: ViewPanelModel
    let board: KanbanBoard
    let open: (String, Int?) -> Void
    @ScaledMetric private var regularLaneWidth: CGFloat = 280

    var body: some View {
        GeometryReader { proxy in
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(Array(board.lanes.enumerated()), id: \.offset) { _, lane in
                        BoardLane(model: model, board: board, lane: lane, open: open)
                            // On the phone one lane is nearly as wide as the screen, the next one peeks in.
                            .frame(width: laneWidth(in: proxy.size.width), height: proxy.size.height - 24)
                    }
                }
                .padding(12)
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .overlay {
                if board.cardCount == 0 {
                    ContentUnavailableView(
                        "No cards", icon: .kanban,
                        description: Text("Change the source, the filter or the lanes in the definition of the view.")
                    )
                    .allowsHitTesting(false)
                }
            }
        }
    }

    private func laneWidth(in width: CGFloat) -> CGFloat {
        max(200, min(regularLaneWidth, width * 0.86))
    }
}

private struct BoardLane: View {
    let model: ViewPanelModel
    let board: KanbanBoard
    let lane: KanbanLane
    let open: (String, Int?) -> Void
    @State private var isTargeted = false
    @Environment(\.themePalette) private var palette

    /// The colors on the lane: the ones of the page until the theme colors the lane.
    private var colors: ThemePalette { palette.ownSurface(.kanbanLaneBG) ?? palette }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(ViewMessages.lane(lane.id, by: board.layout.by))
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(colors.muted)
                Text(verbatim: CountText.limited(lane.cards.count, limit: lane.limit))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(lane.isOverLimit ? colors.dangerText : colors.muted)
                    .accessibilityHint(lane.isOverLimit ? Text("More cards than the limit of the lane.") : Text(""))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(lane.cards, id: \.id) { card in
                        BoardCard(model: model, board: board, card: card, laneID: lane.id, open: open)
                    }
                }
            }
        }
        .padding(10)
        .background(
            palette.rect(10)
                .fill(
                    isTargeted
                        ? palette.accent.opacity(0.12)
                        : palette.ownSurface(.kanbanLaneBG)?.background ?? palette.chrome)
        )
        .overlay(
            palette.rect(10)
                .strokeBorder(
                    lane.isOverLimit ? palette.dangerText.opacity(0.6) : (isTargeted ? palette.accent : .clear))
        )
        .dropDestination(for: ViewDragItem.self) { items, _ in
            guard let item = items.first else { return false }
            Task { await model.moveCard(item.id, fromVault: item.vault, snapshot: item.snapshot, toLane: lane.id) }
            return true
        } isTargeted: {
            isTargeted = $0
        }
    }
}

private struct BoardCard: View {
    let model: ViewPanelModel
    let board: KanbanBoard
    let card: KanbanCard
    let laneID: String?
    let open: (String, Int?) -> Void
    @Environment(\.themePalette) private var palette

    /// The other lanes, in the order of the board.
    private var targets: [KanbanLane] { board.lanes.filter { $0.id != laneID } }

    private var look: TaskEntryAppearance { TaskEntryAppearance(state: card.taskState) }

    /// The colors on the card: the ones of the page until the theme colors the card.
    private var colors: ThemePalette { palette.ownSurface(.cardBG) ?? palette }

    private var showsStripe: Bool { card.line != nil && look.showsStripe }

    var body: some View {
        Button {
            open(card.notePath, card.line)
        } label: {
            label
        }
        .buttonStyle(.plain)
        .draggable(ViewDragItem(id: card.id, vault: model.vaultIdentity, snapshot: model.dragSnapshot()))
        .contextMenu {
            Menu {
                ForEach(targets, id: \.id) { lane in
                    Button(ViewMessages.lane(lane.id, by: board.layout.by)) { move(to: lane.id) }
                }
            } label: {
                Label("Move to", icon: .moveNote)
            }
        }
        .accessibilityActions {
            ForEach(targets, id: \.id) { lane in
                Button("Move to \(ViewMessages.lane(lane.id, by: board.layout.by))") { move(to: lane.id) }
            }
        }
    }

    private func move(to lane: String?) {
        Task { await model.moveCard(card.id, toLane: lane) }
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if card.line != nil {
                    Text(TaskLineMarkdown.attributed(card.title)).strikethrough(look.isStruckThrough)
                } else {
                    Text(card.title)
                }
            }
            .font(.body.weight(.medium))
            .foregroundStyle(look.isMuted ? colors.muted : colors.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            details
            if card.line != nil {
                Text(verbatim: TaskNoteLink(notePath: card.notePath).text).font(.caption).foregroundStyle(colors.muted)
                    .lineLimit(1)
            }
        }
        .padding(10)
        .padding(.leading, showsStripe ? 3 : 0)
        .background(colors.background, in: palette.rect(8))
        .overlay(alignment: .leading) {
            if showsStripe { Rectangle().fill(colors.accent).frame(width: 3) }
        }
        .clipShape(palette.rect(8))
        .overlay(palette.rect(8).strokeBorder(palette.cardBorder))
        .contentShape(palette.rect(8))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var details: some View {
        if card.due != nil || card.priority != nil || !card.tags.isEmpty {
            // With large text the chips go below each other instead of being cut.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { chips }
                VStack(alignment: .leading, spacing: 4) { chips }
            }
            .font(.caption)
        }
    }

    @ViewBuilder private var chips: some View {
        if let due = card.taskDue {
            let isOverdue = card.isOverdue()
            let text = Text(verbatim: TaskDueText.text(due)).fontWeight(.medium)
            if isOverdue, let chip = colors.overdueChip {
                text.foregroundStyle(chip.label)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(chip.fill, in: colors.chipRect(4))
            } else {
                text.foregroundStyle(isOverdue ? colors.dangerText : colors.accent)
            }
        }
        if let priority = card.priority {
            Text(priority.token).bold().foregroundStyle(colors.cardPriority)
        }
        ForEach(card.tags, id: \.self) { tag in
            Text("#" + tag).foregroundStyle(colors.muted)
        }
    }
}
