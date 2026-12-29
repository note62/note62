import IconKit
import IconKitUI
import Observation
import SwiftUI
import TasksKit
import ThemeKit

/// What the strip above an open habit note (#1436) shows: the habit as the text of the note says it now.
@MainActor
@Observable
final class HabitStripModel {
    /// A change of any of these may change the strip.
    struct Request: Hashable {
        let text: String
        let index: Int
        let day: Int
        /// The list follows the folder roles, which may leave the note out.
        let isListed: Bool
    }

    let session: VaultSession
    let note: OpenNote
    /// Nil when the note is no habit the app counts.
    private(set) var habit: Habit?
    /// The question before today is removed.
    var removal: HabitRemoval?

    init(session: VaultSession, note: OpenNote) {
        self.session = session
        self.note = note
    }

    var request: Request {
        Request(
            text: note.text, index: session.indexRevision, day: session.dayRevision,
            isListed: session.habits.contains { $0.path == note.path })
    }

    /// Reads the habit from the text, at once, and asks the index whether the note counts.
    func refresh() async {
        let (path, text) = (note.path, note.text)
        guard session.externalFile?.note !== note, !session.isLockedPath(path), let index = session.index,
            let today = session.habitToday
        else {
            habit = nil
            return
        }
        let parsed = await OffMain.job { Habit(path: path, text: text, today: today) }.value
        var counted = false
        if parsed != nil { counted = (try? await index.countsInOverviews(path: path)) ?? false }
        // A newer text has its own refresh.
        guard !Task.isCancelled, text == note.text else { return }
        habit = counted ? parsed : nil
    }

    /// Checks today or asks to remove it.
    func toggleToday() {
        guard let habit else { return }
        removal = session.toggleHabit(atPath: note.path, checked: !habit.status.isCheckedToday)
    }
}

extension EnvironmentValues {
    /// Opens the detail of the habit of the path, from the strip of its note. Without it the middle column of the
    /// session shows it, which only the Mac has.
    @Entry public var openHabitDetail: (@MainActor (String) -> Void)?
}

/// The strip above the text of a habit note, in the editor and in the preview. Only the app shows it: nothing of it
/// is in the file, a copy, a print or an export.
struct HabitStrip: View {
    @State private var model: HabitStripModel
    private let palette: ThemePalette
    @Environment(\.openHabitDetail) private var openDetail
    @Environment(\.locale) private var locale

    init(session: VaultSession, note: OpenNote, palette: ThemePalette) {
        _model = State(initialValue: HabitStripModel(session: session, note: note))
        self.palette = palette
    }

    var body: some View {
        // A stack and not a group: the task stays on a view that is there while there is no strip.
        VStack(spacing: 0) {
            if let habit = model.habit { strip(habit) }
        }
        .task(id: model.request) { await model.refresh() }
        .habitRemovalAlert($model.removal, session: model.session)
    }

    private func strip(_ habit: Habit) -> some View {
        // One line where there is room; on a narrow iPhone the controls go below the words.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                icon
                words(habit).fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                controls(habit)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 10) {
                    icon
                    words(habit)
                    Spacer(minLength: 0)
                }
                controls(habit)
            }
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.chrome)
        .overlay(alignment: .bottom) { ThinDivider(palette: palette) }
        .accessibilityElement(children: .contain)
    }

    private var icon: some View {
        AppIconView(.target).foregroundStyle(palette.accent).accessibilityHidden(true)
    }

    private func showOverview() {
        let path = model.note.path
        if let openDetail { openDetail(path) } else { model.session.showHabit(atPath: path) }
    }

    private func words(_ habit: Habit) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Habit").fontWeight(.semibold)
                if let goal = HabitDetailText.goalWords(habit, locale: locale) { Text(verbatim: goal) }
            }
            .foregroundStyle(palette.text)
            Text(verbatim: HabitDetailText.stateWords(habit))
                .font(.caption)
                .foregroundStyle(habit.status.state == .done ? palette.success : palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            if let failure = model.session.habitFailure {
                Text(verbatim: HabitDetailModel.message(failure))
                    .font(.caption)
                    .foregroundStyle(palette.dangerText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func controls(_ habit: Habit) -> some View {
        let mark = HabitMark(habit.status)
        let checked = habit.status.isCheckedToday
        return HStack(spacing: 10) {
            Button {
                model.toggleToday()
            } label: {
                HStack(spacing: 6) {
                    HabitMarkBox(mark, palette: palette, side: 18)
                    Text("Today").foregroundStyle(palette.text)
                }
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(checked ? Text("Uncheck Today") : Text("Check Today"))
            .accessibilityValue(Text(verbatim: HabitText.state(mark)))
            Button("Show Overview") { showOverview() }
                .buttonStyle(AppButtonStyle(.secondary, palette: palette))
        }
    }
}
