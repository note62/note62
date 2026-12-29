import SharedUI
import SwiftUI
import ThemeKit

/// The list of all habits (#1052), behind the chip Habits of the tasks. The order does not follow the states.
struct HabitList: View {
    let session: VaultSession
    /// The path of the habit whose detail is beside the list.
    var selected: String?
    let open: (Habit) -> Void
    @Environment(\.themePalette) private var palette

    var body: some View {
        List {
            ForEach(session.habits) { habit in
                HabitListRow(
                    session: session, habit: habit, detail: HabitText.progress(habit),
                    isSelected: habit.path == selected, open: open)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }
}

/// The check box of today, the name and the detail; a tap beside the box opens the habit.
struct HabitListRow: View {
    let session: VaultSession
    let habit: Habit
    let detail: String
    var isSelected = false
    let open: (Habit) -> Void
    @Environment(\.themePalette) private var palette
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 20
    @State private var removal: HabitRemoval?

    var body: some View {
        let mark = HabitMark(habit.status)
        let checked = habit.status.isCheckedToday
        HStack(spacing: 0) {
            Button {
                removal = session.toggleHabit(atPath: habit.path, checked: !checked)
            } label: {
                HabitMarkBox(mark, palette: palette, side: side)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(checked ? Text("Uncheck Today") : Text("Check Today"))
            .accessibilityValue(Text(verbatim: "\(habit.name), \(HabitText.state(mark))"))
            Button {
                open(habit)
            } label: {
                text
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 14))
        // From the text: the inset of the row and the check box are before it.
        .rowLine(leading: 50, fill: isSelected ? palette.accentSoft : Color.clear)
        .habitRemovalAlert($removal, session: session)
    }

    /// The detail stands at the right end; at the large text sizes under the name.
    @ViewBuilder private var text: some View {
        let name = Text(verbatim: habit.name).foregroundStyle(palette.text)
        let progress = Text(verbatim: detail).font(.footnote).foregroundStyle(palette.muted).monospacedDigit()
        if textSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                name
                progress
            }
            .padding(.vertical, 8)
        } else {
            HStack(spacing: 8) {
                name.lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                progress.lineLimit(2).multilineTextAlignment(.trailing)
            }
        }
    }
}
