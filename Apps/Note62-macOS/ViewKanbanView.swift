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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(ViewText.lane(lane.id, by: board.layout.by))
                    .chromeFont(11, .semibold)
                    .textCase(.uppercase)
                    .tracking(0.66)
                    .foregroundStyle(chrome.muted)
                    .lineLimit(1)
                Text(verbatim: CountText.limited(lane.cards.count, limit: lane.limit))
                    .chromeFont(11, .medium)
                    .foregroundStyle(lane.isOverLimit ? chrome.danger : .secondary)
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
                .fill(isTargeted ? chrome.accent.opacity(0.12) : chrome.chrome)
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
            .foregroundStyle(look.isMuted ? chrome.muted : Color.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 6) {
                if let due = card.due { TaskDueChip(due: due.taskDue, isOverdue: Self.isOverdue(due, card)) }
                if let priority = card.priority {
                    Text(priority.token).chromeFont(11, .bold).foregroundStyle(chrome.dangerText)
                }
                ForEach(card.tags, id: \.self) { tag in
                    Text("#" + tag).chromeFont(11).foregroundStyle(chrome.muted)
                }
            }
            if card.line != nil {
                Text(card.notePath).chromeFont(11).foregroundStyle(chrome.muted).lineLimit(1)
            }
        }
        .padding(10)
        .padding(.leading, showsStripe ? 3 : 0)
        .background(chrome.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .leading) {
            if showsStripe { Rectangle().fill(chrome.accent).frame(width: 3) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(chrome.border))
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .help(card.line != nil ? TaskLineMarkdown.plain(card.title) : card.title)
        .accessibilityElement(children: .combine)
    }

    /// The state of a task card; a note card has none and gets no stripe.
    private var look: TaskEntryAppearance { TaskEntryAppearance(state: card.taskState) }

    private var showsStripe: Bool { card.line != nil && look.showsStripe }

    /// A task that is open and past its date (a time that has come counts today), like the list of tasks.
    private static func isOverdue(_ due: ViewDate, _ card: KanbanCard, now: Date = Date()) -> Bool {
        guard card.line != nil, card.taskState != .done, card.taskState != .cancelled, card.taskState != .postponed,
            let today = TaskDates.day(now)
        else { return false }
        if due.day < today { return true }
        guard due.day == today, let second = due.secondOfDay else { return false }
        let parts = Calendar.current.dateComponents([.hour, .minute], from: now)
        return second <= ((parts.hour ?? 0) * 60 + (parts.minute ?? 0)) * 60
    }
}

private extension ViewDate {
    /// The date of a card as the due date of a task (the same chip as in the list).
    var taskDue: TaskDue {
        TaskDue(date: day, time: secondOfDay.flatMap { TaskTime(hour: $0 / 3600, minute: $0 % 3600 / 60) })
    }
}
