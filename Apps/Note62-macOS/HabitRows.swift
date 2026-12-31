import SharedUI
import SwiftUI
import ThemeKit

/// The habits under the views of tasks (#1052); nothing while there is none. The order does not follow the states.
struct HabitsSidebarSection: View {
    let session: VaultSession
    @Environment(\.chrome) private var chrome

    var body: some View {
        if !session.habits.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                SidebarHeading(title: "Habits")
                    .padding(.horizontal, 8)
                ForEach(session.habits) { habit in
                    HabitRow(session: session, habit: habit, detail: HabitText.progress(habit))
                        .padding(.horizontal, 8)
                        .modifier(HoverBackground(selected: session.shownHabitPath == habit.path))
                }
                if let failure = session.habitFailure {
                    HabitFailureRow(session: session, failure: failure).padding(.horizontal, 8)
                }
            }
        }
    }
}

/// The habits still to do today, below the tasks of Today: urgent, open, then missed.
struct TodayHabitsSection: View {
    let session: VaultSession

    var body: some View {
        let habits = session.todaysHabits
        VStack(alignment: .leading, spacing: 0) {
            if !habits.isEmpty {
                SidebarHeading(title: "Habits")
                ForEach(habits) { habit in
                    HabitRow(session: session, habit: habit, detail: HabitText.todayDetail(habit))
                        .padding(.horizontal, 8)
                        .modifier(HoverBackground())
                        .padding(.horizontal, -8)
                }
            }
            if let failure = session.habitFailure {
                HabitFailureRow(session: session, failure: failure)
            }
        }
    }
}

/// A heading of the sidebar ("Tasks", "Habits", "Task Views"), written like the heading of a group of tasks.
struct SidebarHeading: View {
    let title: LocalizedStringKey
    @Environment(\.chrome) private var chrome

    var body: some View {
        Text(title)
            .chromeFont(11, .semibold)
            .tracking(0.66)
            .textCase(.uppercase)
            .foregroundStyle(chrome.sectionHeading)
            .padding(.top, 12)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The check box of today, the name, which opens the detail, and the detail at the right end.
private struct HabitRow: View {
    let session: VaultSession
    let habit: Habit
    let detail: String
    @Environment(\.chrome) private var chrome
    @State private var removal: HabitRemoval?

    var body: some View {
        let mark = HabitMark(habit.status)
        let checked = habit.status.isCheckedToday
        HStack(spacing: 8) {
            Button {
                removal = session.toggleHabit(atPath: habit.path, checked: !checked)
            } label: {
                HabitMarkBox(mark, palette: chrome, side: 16)
                    .padding(1)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(checked ? Text("Uncheck Today") : Text("Check Today"))
            .accessibilityLabel(checked ? Text("Uncheck Today") : Text("Check Today"))
            .accessibilityValue(Text(verbatim: HabitText.state(mark)))
            Button {
                session.showHabit(atPath: habit.path)
            } label: {
                HStack(spacing: 8) {
                    Text(verbatim: habit.name)
                        .chromeFont(12.5)
                        .foregroundStyle(chrome.text)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: detail)
                        .chromeFont(11.5)
                        .foregroundStyle(chrome.muted)
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .frame(height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(session.shownHabitPath == habit.path ? .isSelected : [])
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: habit.name))
        .habitRemovalAlert($removal, session: session)
    }
}

private struct HoverBackground: ViewModifier {
    /// The habit whose detail is shown.
    var selected = false
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 6).fill(fill))
            .onHover { hovering = $0 }
    }

    private var fill: Color { selected ? chrome.accentSoft : hovering ? chrome.hover : .clear }
}

private struct HabitFailureRow: View {
    let session: VaultSession
    let failure: TaskEditFailure
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            AppIconView(.alert).foregroundStyle(chrome.dangerText)
            Text(verbatim: HabitText.failure(failure))
                .chromeFont(12)
                .foregroundStyle(chrome.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            AppIconButton(.close, label: "Dismiss") { session.dismissHabitFailure() }
        }
        .padding(.vertical, 4)
    }
}
