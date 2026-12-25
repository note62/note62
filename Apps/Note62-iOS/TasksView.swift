import SharedUI
import SwiftUI
import TasksKit
import ThemeKit

/// The views of tasks (docs/07, "Pohledy"): Today, Upcoming, Overdue, All and Done, over the index. Shows the tasks
/// of the vault in a list; a circle changes the state of a task (written into its note, like on the Mac), a tap on
/// the row opens the note on the line of the task, and the swipe completes the task or moves it to tomorrow.
struct TasksView: View {
    let session: VaultSession
    /// A tap on the row of a task.
    let open: (TaskViewRow) -> Void
    /// The buttons of the board and of the calendar of tasks.
    let show: (NewViewKind) -> Void
    /// Where the board and the calendar are offered: the left side of the bar of the phone has the menu.
    var viewButtons = ToolbarItemPlacement.topBarLeading
    /// The view shown, where the window chooses it too (the rail of the iPad, #1330).
    var chosen: Binding<TaskViewKind>?
    /// Made once, when the view appears (a view is built many times, its state only once).
    @State private var model: TaskViewModel?

    var body: some View {
        if let model {
            TasksContent(session: session, model: model, open: open, show: show, viewButtons: viewButtons)
                .onChange(of: chosen?.wrappedValue) { if let kind = chosen?.wrappedValue { model.select(kind) } }
                .onChange(of: model.kind) { chosen?.wrappedValue = model.kind }
        } else {
            Color.clear.onAppear {
                model = TaskViewModel(session: session, kind: chosen?.wrappedValue ?? .today)
            }
        }
    }
}

/// The list of tasks of ``TasksView``.
private struct TasksContent: View {
    let session: VaultSession
    let model: TaskViewModel
    let open: (TaskViewRow) -> Void
    let show: (NewViewKind) -> Void
    let viewButtons: ToolbarItemPlacement
    @Environment(\.isPlaceShown) private var isShown
    @Environment(\.themePalette) private var palette
    @Environment(\.scenePhase) private var scenePhase

    /// The views of the chips, in the order of docs/09.
    private static let kinds: [TaskViewKind] = [.today, .upcoming, .overdue, .byArea, .postponed, .done]

    /// Everything that makes the tasks of the view be evaluated again.
    private struct Trigger: Hashable {
        var index: Int
        var day: Int
        var kind: TaskViewKind
        var doneDays: Int
        var stale: Bool
        /// The roles of the folders and the areas under them decide how tasks are grouped.
        var roles: String
    }

    var body: some View {
        VStack(spacing: 0) {
            kindBar
            content
        }
        .background(palette.underGradient(palette.background))
        .navigationTitle("Tasks")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: viewButtons) {
                Button {
                    show(.taskBoard)
                } label: {
                    Label("Board of Tasks", icon: .kanban)
                }
            }
            ToolbarItem(placement: viewButtons) {
                Button {
                    show(.calendar)
                } label: {
                    Label("Calendar", icon: .calendar)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let failure = model.failure { FailureBar(failure: failure) { model.dismissFailure() } }
        }
        .task(
            id: Trigger(
                index: session.indexRevision, day: session.dayRevision, kind: model.kind, doneDays: model.doneDays,
                stale: model.needsReload, roles: rolesKey)
        ) {
            await model.reload()
        }
        // A task completed here leaves the view when the app goes to the background or the view is left.
        .onChange(of: scenePhase) { if scenePhase != .active { model.flushPendingRemovals() } }
        .onDisappear { model.flushPendingRemovals() }
        .onChange(of: isShown) { if !isShown { model.flushPendingRemovals() } }
    }

    private var rolesKey: String {
        session.vault.folderRoles.fingerprint
    }

    private func title(_ kind: TaskViewKind) -> Text {
        kind == .byArea ? Text("All") : TaskViewTitle.text(kind)
    }

    // MARK: Views

    private var kindBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Self.kinds, id: \.self) { kind in
                    Button {
                        model.select(kind)
                    } label: {
                        title(kind)
                    }
                    .buttonStyle(AppButtonStyle(model.kind == kind ? .selected : .secondary, palette: palette))
                    // The style is 24 pt high; the touch target is the size of a finger.
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .onTapGesture { model.select(kind) }
                    .accessibilityAddTraits(model.kind == kind ? .isSelected : [])
                }
            }
            .padding(.horizontal, 14)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Views of tasks"))
    }

    @ViewBuilder private var content: some View {
        if !model.isLoaded {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.sections.isEmpty {
            empty
        } else {
            List {
                ForEach(model.sections) { section in
                    Section {
                        ForEach(section.rows) { row in
                            TaskRowView(row: row, model: model, open: open)
                        }
                    } header: {
                        header(section)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .animation(.easeOut(duration: 0.25), value: model.sections.flatMap { $0.rows.map(\.id) })
        }
    }

    @ViewBuilder private func header(_ section: TaskViewSection) -> some View {
        let text = section.title(grouping: model.grouping, dayText: session.taskTexts.day)
        if !text.isEmpty {
            Text(verbatim: text)
                .font(.caption.weight(.semibold))
                .textCase(.uppercase)
                .tracking(0.6)
                .foregroundStyle(section.kind == .overdue ? palette.dangerText : palette.muted)
                .accessibilityAddTraits(.isHeader)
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

/// Why the last change of a task was not written; the bar stays until it is dismissed.
private struct FailureBar: View {
    let failure: TaskEditFailure
    let dismiss: () -> Void
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(spacing: 8) {
            AppIconView(.alert).foregroundStyle(palette.dangerText)
            Text(verbatim: TaskEditFailureText.message(failure)).font(.footnote)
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
