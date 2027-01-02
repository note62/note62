import SharedUI
import SwiftUI
import TasksKit
import ThemeKit

/// The first screen of Tasks (docs/09): the views with their numbers, the habits, the board, the calendar and the
/// saved views over tasks, as in the panel of the Mac.
struct TaskViewsList: View {
    let session: VaultSession
    /// What was opened last, or what is on screen beside the list.
    let selected: TasksRoute
    let open: (TasksRoute) -> Void
    @Environment(\.themePalette) private var palette

    private var saved: [SavedViewItem] { session.savedTaskViews.filter(\.isReadable) }

    var body: some View {
        List {
            ForEach(TaskViewKind.listed, id: \.self) { kind in
                row(
                    .view(kind), TaskViewTitle.text(kind), icon: TaskViewTitle.symbol(kind),
                    count: session.taskCounts.count(of: kind))
            }
            if !session.habits.isEmpty {
                ListHeading(text: Text("Habits"))
                ForEach(session.habits) { habit in
                    HabitListRow(
                        session: session, habit: habit, detail: HabitText.progress(habit),
                        isSelected: selected == .habit(habit.path), open: { open(.habit($0.path)) })
                }
            }
            ListHeading(text: Text("Task Views"))
            ForEach(NewViewKind.listedTaskViews, id: \.self) { kind in
                row(
                    .fixed(kind), Text(verbatim: TaskViewTitle.string(kind)), icon: TaskViewTitle.symbol(kind))
            }
            if !saved.isEmpty {
                ThinDivider(palette: palette)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .accessibilityHidden(true)
                ForEach(saved) { item in
                    row(.saved(item.name), Text(verbatim: item.name), icon: TaskViewTitle.symbol(item))
                }
            }
        }
        .listStyle(.plain)
        // The list would keep its rows 44 pt high; they are as dense as the tree of notes.
        .environment(\.defaultMinListRowHeight, 0)
        .listRowSpacing(0)
        .contentMargins(.top, 6, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(palette.underGradient(palette.background))
        .navigationTitle("Tasks")
        .flatBar()
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let failure = session.habitFailure {
                FailureBar(message: HabitText.failure(failure)) { session.dismissHabitFailure() }
            }
        }
    }

    private func row(_ route: TasksRoute, _ title: Text, icon: AppIcon, count: Int? = nil) -> some View {
        SelectableRow(
            selected: selected == route, select: { open(route) }, title: title, icon: icon, count: count,
            isTree: true, showsZero: true, hasArrowColumn: false
        )
        // One element for VoiceOver: the name and the number.
        .accessibilityElement(children: .combine)
        .accessibilityAction { open(route) }
    }
}

/// The heading of a group of tasks or of views. A row of its own: the header of a section would leave an empty space
/// above it.
struct ListHeading: View {
    let text: Text
    var isOverdue = false
    @Environment(\.themePalette) private var palette

    var body: some View {
        text
            .font(.caption.weight(.semibold))
            .textCase(.uppercase)
            .tracking(0.6)
            .foregroundStyle(isOverdue ? palette.dangerText : palette.sectionHeading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .listRowInsets(EdgeInsets(top: 12, leading: 14, bottom: 4, trailing: 14))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

/// Tasks show Today on every new day, also when the app was away at midnight.
struct TasksDayChange: ViewModifier {
    let session: VaultSession
    @Binding var place: TasksPlace
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onAppear { place.follow(TaskDates.day(Date())) }
            .onChange(of: session.dayRevision) { place.follow(TaskDates.day(Date())) }
            .onChange(of: scenePhase) { if scenePhase == .active { place.follow(TaskDates.day(Date())) } }
    }
}
