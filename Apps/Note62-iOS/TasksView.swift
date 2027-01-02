import SharedUI
import SwiftUI
import TasksKit
import ThemeKit

/// The tasks of a view (docs/07, "Pohledy"), over the list of the views (``TaskViewsList``). A circle changes the state
/// of a task (written into its note, like on the Mac), a tap on the row opens the note on the line of the task, and
/// the swipe completes the task or moves it to tomorrow.
struct TasksView: View {
    let session: VaultSession
    /// Another view needs another identity: the model is made once, for the first one.
    let kind: TaskViewKind
    /// A tap on the row of a task.
    let open: (TaskViewRow) -> Void
    /// A tap on a habit opens its detail; the path of the one whose detail is beside the list.
    let openHabit: (Habit) -> Void
    var selectedHabit: String?
    /// Made once, when the view appears (a view is built many times, its state only once).
    @State private var model: TaskViewModel?
    @Environment(\.themePalette) private var palette

    var body: some View {
        Group {
            if let model {
                TasksContent(
                    session: session, model: model, open: open, openHabit: openHabit, selectedHabit: selectedHabit)
            } else {
                Color.clear.onAppear { model = TaskViewModel(session: session, kind: kind) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.underGradient(palette.background))
        .navigationTitle(TaskViewTitle.text(kind))
        .flatBar()
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The list of tasks of ``TasksView``.
private struct TasksContent: View {
    let session: VaultSession
    let model: TaskViewModel
    let open: (TaskViewRow) -> Void
    let openHabit: (Habit) -> Void
    let selectedHabit: String?
    @Environment(\.isPlaceShown) private var isShown
    @Environment(\.scenePhase) private var scenePhase

    /// Everything that makes the tasks of the view be evaluated again.
    private struct Trigger: Hashable {
        var index: Int
        var day: Int
        var doneDays: Int
        var stale: Bool
        /// The roles of the folders and the areas under them decide how tasks are grouped.
        var roles: String
    }

    var body: some View {
        // The modifiers sit on a container that stays; the list and the empty text come and go inside it.
        VStack(spacing: 0) { content }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if let failure = model.failure {
                        FailureBar(message: TaskEditFailureText.message(failure)) { model.dismissFailure() }
                    }
                    if let failure = session.habitFailure, model.kind == .today {
                        FailureBar(message: HabitText.failure(failure)) { session.dismissHabitFailure() }
                    }
                }
            }
            .task(
                id: Trigger(
                    index: session.indexRevision, day: session.dayRevision, doneDays: model.doneDays,
                    stale: model.needsReload,
                    roles: session.vault.folderRoles.fingerprint)
            ) {
                await model.reload()
            }
            // A task completed here leaves the view when the app goes to the background or the view is left.
            .onChange(of: scenePhase) { if scenePhase != .active { model.flushPendingRemovals() } }
            .onDisappear { model.flushPendingRemovals() }
            .onChange(of: isShown) { if !isShown { model.flushPendingRemovals() } }
    }

    /// Today also lists the habits still to do, under the tasks.
    private var todaysHabits: [Habit] { model.kind == .today ? session.todaysHabits : [] }

    @ViewBuilder private var content: some View {
        if !model.isLoaded {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.sections.isEmpty && todaysHabits.isEmpty {
            empty
        } else {
            List {
                ForEach(model.sections) { section in
                    header(section)
                    ForEach(section.rows) { row in
                        TaskRowView(row: row, model: model, open: open)
                    }
                }
                habitsOfToday
            }
            .listStyle(.plain)
            // The headings are lower than the 44 pt of the list; the tasks and the habits set their own height.
            .environment(\.defaultMinListRowHeight, 0)
            .scrollContentBackground(.hidden)
            .animation(.easeOut(duration: 0.25), value: model.sections.flatMap { $0.rows.map(\.id) })
        }
    }

    @ViewBuilder private var habitsOfToday: some View {
        if !todaysHabits.isEmpty {
            ListHeading(text: Text("Habits"))
            ForEach(todaysHabits) { habit in
                HabitListRow(
                    session: session, habit: habit, detail: HabitText.todayDetail(habit),
                    isSelected: habit.path == selectedHabit, open: openHabit)
            }
        }
    }

    @ViewBuilder private func header(_ section: TaskViewSection) -> some View {
        let text = section.title(grouping: model.grouping, dayText: session.taskTexts.day)
        if !text.isEmpty {
            ListHeading(text: Text(verbatim: text), isOverdue: section.kind == .overdue)
        }
    }

    @ViewBuilder private var empty: some View {
        if model.kind == .today {
            ContentUnavailableView(
                "Nothing is burning today", icon: .tasks,
                description: Text("A task with a date looks like `- [ ] Call the plumber @2026-12-24`."))
        } else {
            ContentUnavailableView("No tasks here", icon: .tasks)
        }
    }
}

/// Why the last change of a task or of a habit was not written; the bar stays until it is dismissed.
struct FailureBar: View {
    let message: String
    let dismiss: () -> Void
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(spacing: 8) {
            AppIconView(.alert).foregroundStyle(palette.dangerText)
            Text(verbatim: message).font(.footnote)
            Spacer(minLength: 0)
            Button(action: dismiss) {
                AppIconView(.close).frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Dismiss"))
        }
        .foregroundStyle(palette.text)
        .padding(.leading, 14)
        .background(palette.underGradient(palette.chrome))
        .overlay(alignment: .top) { Rectangle().fill(palette.border).frame(height: 1 / 3) }
    }
}
