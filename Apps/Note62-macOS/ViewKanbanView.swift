import EditorKit
import SharedUI
import SwiftUI
import TasksKit
import ViewsKit

/// A board of notes or tasks (docs/18). A card dropped on another lane changes the state, the tag or the
/// property of the lane in the file.
struct ViewKanbanView: View {
    @Environment(\.chrome) private var chrome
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
        // Without the frame a board without lanes is as high as its empty content and cuts the empty state.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(chrome.background)
        .overlay {
            if board.cardCount == 0 {
                ContentUnavailableView(
                    "No cards", icon: .kanban,
                    description: Text("Change the source, the filter or the lanes in the definition of the view."))
            }
        }
    }
}

private struct LaneView: View {
    @Environment(\.chrome) private var chrome
    let session: VaultSession
    let model: ViewPanelModel
    let board: KanbanBoard
    let lane: KanbanLane

    @State private var isTargeted = false

    /// The colors on the lane: the ones of the window until the theme colors the lane.
    private var colors: ChromePalette { chrome.ownSurface(.kanbanLaneBG) ?? chrome }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(ViewText.lane(lane.id, by: board.layout.by))
                    .chromeFont(11, .semibold)
                    .textCase(.uppercase)
                    .tracking(0.66)
                    .foregroundStyle(colors.muted)
                    .lineLimit(1)
                Text(verbatim: CountText.limited(lane.cards.count, limit: lane.limit))
                    .chromeFont(11, .medium)
                    .foregroundStyle(
                        lane.isOverLimit
                            ? colors.danger : chrome.ownSurface(.kanbanLaneBG)?.muted ?? .secondary
                    )
                    .help(lane.isOverLimit ? Text("More cards than the limit of the lane.") : Text(""))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(lane.cards, id: \.id) { card in
                        Button {
                            session.open(card.notePath, line: card.line.map { .disk(DiskLine($0)) })
                        } label: {
                            CardView(card: card)
                        }
                        .buttonStyle(.plain)
                        .draggable(
                            ViewDragItem(id: card.id, vault: model.vaultIdentity, snapshot: model.dragSnapshot()))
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
                .fill(
                    isTargeted
                        ? chrome.accent.opacity(0.12)
                        : chrome.ownSurface(.kanbanLaneBG)?.background ?? chrome.chrome)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(lane.isOverLimit ? chrome.danger.opacity(0.6) : (isTargeted ? chrome.accent : .clear))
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

private struct CardView: View {
    @Environment(\.chrome) private var chrome
    let card: KanbanCard

    /// The colors on the card: the ones of the page until the theme colors the card.
    private var colors: ChromePalette { chrome.ownSurface(.cardBG) ?? chrome }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if card.line != nil {
                    TaskLineText(text: card.title, look: look)
                } else {
                    Text(card.title)
                }
            }
            .chromeFont(13, .medium)
            .foregroundStyle(look.isMuted ? colors.muted : chrome.ownSurface(.cardBG)?.text ?? Color.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                if let due = card.taskDue { TaskDueChip(due: due, isOverdue: card.isOverdue()) }
                if let priority = card.priority {
                    Text(priority.token).chromeFont(11, .bold).foregroundStyle(colors.dangerText)
                }
                ForEach(card.tags, id: \.self) { tag in
                    Text("#" + tag).chromeFont(11).foregroundStyle(colors.muted)
                }
            }
            if card.line != nil {
                Text(verbatim: TaskNoteLink(notePath: card.notePath).text).chromeFont(11).foregroundStyle(colors.muted)
                    .lineLimit(1)
            }
        }
        .padding(10)
        .padding(.leading, showsStripe ? 3 : 0)
        .environment(\.chrome, colors)
        .background(colors.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .leading) {
            if showsStripe { Rectangle().fill(colors.accent).frame(width: 3) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(chrome.cardBorder))
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .help(card.line != nil ? TaskLineMarkdown.plain(card.title) : card.title)
        .accessibilityElement(children: .combine)
    }

    /// The state of a task card; a note card has none and gets no stripe.
    private var look: TaskEntryAppearance { TaskEntryAppearance(state: card.taskState) }

    private var showsStripe: Bool { card.line != nil && look.showsStripe }
}
