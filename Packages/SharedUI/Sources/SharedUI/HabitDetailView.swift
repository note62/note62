import IconKit
import IconKitUI
import SwiftUI
import TasksKit
import ThemeKit

/// The detail of a habit (#1052), the same on the Mac, the iPad and the iPhone: the goal and its state, the
/// calendar of a month, where a day is added or removed, the last weeks or months and the statistics.
///
/// The one who shows it gives it `.id(path)`, so that another habit starts at the month of today.
public struct HabitDetailView: View {
    @State private var model: HabitDetailModel
    private let openNote: (String) -> Void
    @Environment(\.themePalette) private var environmentPalette
    @Environment(\.locale) private var locale
    /// The text size of the system on iOS; 1 on the Mac.
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    #if !os(macOS)
    /// The first day of the period whose box was tapped; there is no hover to show its text.
    @State private var shownPeriod: TaskDate?
    #endif

    /// - Parameters:
    ///   - path: `Habit.path` of the habit.
    ///   - openNote: opens the note of the path.
    public init(session: VaultSession, path: String, openNote: @escaping (String) -> Void) {
        _model = State(initialValue: HabitDetailModel(session: session, path: path))
        self.openNote = openNote
    }

    private var palette: ThemePalette { environmentPalette.scoped(to: .page) }

    public var body: some View {
        @Bindable var model = model
        return Group {
            if let habit = model.habit {
                detail(habit)
            } else if !model.session.habitsAreRead {
                // A restored tab comes before the first read.
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Text("This habit is not here any more")
                        .font(palette.font(15 * scale, .semibold))
                } description: {
                    Text("Its note was moved, deleted or locked, or it has no key “habit” now.")
                        .font(palette.font(13 * scale))
                }
                .foregroundStyle(palette.muted)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.areaBackground)
        .foregroundStyle(palette.text)
        .habitRemovalAlert($model.removal, session: model.session)
        .task(id: model.request) { await model.refresh() }
        .onAppear { model.session.dismissHabitFailure() }
        .onDisappear { model.session.dismissHabitFailure() }
    }

    private func detail(_ habit: Habit) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header(habit)
                if let message = model.failureMessage { failure(message) }
                if let figures = model.figures {
                    // Side by side where there is room, as in the design; otherwise one below the other.
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 32) {
                            calendar(figures, cell: 40)
                            overview(habit, figures)
                        }
                        VStack(alignment: .leading, spacing: 20) {
                            // Alone in its row the calendar takes the width of a phone.
                            calendar(figures, cell: 60)
                            overview(habit, figures)
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func header(_ habit: Habit) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                AppIconView(.target, size: 14).accessibilityHidden(true)
                Text("Habit").font(palette.font(13 * scale, .semibold))
            }
            .foregroundStyle(palette.accent)
            Text(verbatim: habit.name)
                .font(palette.font(18 * scale, .semibold))
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: HabitDetailText.summary(habit, locale: locale))
                .font(palette.font(13 * scale))
                .foregroundStyle(palette.muted)
            Button("Open Note") { openNote(habit.path) }
                .buttonStyle(AppButtonStyle(.secondary, palette: palette))
                .padding(.top, 4)
        }
    }

    private func failure(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            AppIconView(.alert).accessibilityHidden(true)
            Text(verbatim: message).fixedSize(horizontal: false, vertical: true)
            Button("Dismiss") { model.session.dismissHabitFailure() }
                .buttonStyle(AppButtonStyle(.text, palette: palette))
        }
        .font(palette.font(12 * scale))
        .foregroundStyle(palette.dangerText)
    }

    private func caption(_ text: Text) -> some View {
        text.font(palette.font(12 * scale, .semibold))
            .foregroundStyle(palette.muted)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: - The month

    private func calendar(_ figures: HabitDetailFigures, cell: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            monthBar(figures.request.month)
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                GridRow {
                    ForEach(HabitDetailText.weekdays(locale: locale), id: \.self) { name in
                        Text(verbatim: name)
                            .font(palette.font(11 * scale))
                            .foregroundStyle(palette.muted)
                            .accessibilityHidden(true)
                    }
                }
                ForEach(Array(figures.month.enumerated()), id: \.offset) { _, week in
                    GridRow {
                        ForEach(0..<week.count, id: \.self) { column in
                            if let day = week[column] {
                                dayButton(day, today: figures.request.today)
                            } else {
                                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                            }
                        }
                    }
                }
            }
            Text("Select a day to add or remove it.")
                .font(palette.font(12 * scale))
                .foregroundStyle(palette.muted)
                .padding(.top, 4)
        }
        // The ideal width decides whether the overview fits beside it.
        .frame(minWidth: 7 * 30, idealWidth: 7 * 40 * scale, maxWidth: 7 * cell * scale)
    }

    private func monthBar(_ month: TaskDate) -> some View {
        HStack(spacing: 4) {
            caption(Text(verbatim: HabitDetailText.month(month, locale: locale)))
            Spacer(minLength: 8)
            monthButton(.chevronLeft, "Previous Month", offset: -1)
            monthButton(.chevronRight, "Next Month", offset: 1)
                .disabled(!model.canShowNextMonth)
        }
    }

    private func monthButton(_ icon: AppIcon, _ label: LocalizedStringKey, offset: Int) -> some View {
        Button {
            model.showMonth(offset: offset)
        } label: {
            AppIconView(icon, size: 14)
        }
        .buttonStyle(AppButtonStyle(.text, palette: palette))
        .accessibilityLabel(Text(label))
        .help(Text(label))
    }

    private func dayButton(_ day: HabitOverviewDay, today: TaskDate) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppButtonStyle.radius, style: .continuous)
        let done = day.mark == .done
        return Button {
            model.toggle(day.date)
        } label: {
            VStack(spacing: 0) {
                Text(verbatim: "\(day.date.day)").font(palette.font(13 * scale, done ? .semibold : .regular))
                // A mark besides the color.
                Group {
                    switch day.mark {
                    case .done: AppIconView(.check, size: 10)
                    case .missed: AppIconView(.close, size: 10)
                    case .empty, .future: Color.clear.frame(width: 1, height: 10 * scale)
                    }
                }
            }
            .foregroundStyle(done ? palette.areaBackground : palette.text)
            .frame(maxWidth: .infinity, minHeight: 34 * scale)
            .background(shape.fill(done ? palette.success : day.mark == .missed ? .clear : palette.control))
            .overlay(shape.strokeBorder(palette.danger, lineWidth: day.mark == .missed ? 1.5 : 0))
            .padding(2)
            .overlay(
                RoundedRectangle(cornerRadius: AppButtonStyle.radius + 2, style: .continuous)
                    .strokeBorder(palette.text, lineWidth: day.date == today ? 2 : 0)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(day.mark == .future)
        .opacity(day.mark == .future ? 0.4 : 1)
        .accessibilityLabel(Text(verbatim: HabitDetailText.day(day, today: today, locale: locale)))
    }

    // MARK: - The last weeks or months and the statistics

    private func overview(_ habit: Habit, _ figures: HabitDetailFigures) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            switch habit.goal {
            case .perWeek:
                caption(Text("Last 52 Weeks"))
                // A row is a quarter of a year.
                periods(figures.periods, unit: .weeks, columns: 13)
            case .perMonth:
                caption(Text("Last 24 Months"))
                periods(figures.periods, unit: .months, columns: 12)
            case .daily, .weekdays, .unreadable:
                caption(Text("Last 12 Weeks"))
                weeks(figures.weeks)
            }
            if case .unreadable = habit.goal {
                Text(
                    "The goal cannot be read, so there are no statistics. Write for example “every day”, “3x week” or “10x month”."
                )
                .font(palette.font(13 * scale))
                .foregroundStyle(palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 320, alignment: .leading)
            } else {
                statistics(figures.statistics)
            }
        }
    }

    private func weeks(_ weeks: [[HabitOverviewDay]]) -> some View {
        HStack(alignment: .top, spacing: 3) {
            ForEach(weeks, id: \.first?.date) { week in
                VStack(spacing: 3) {
                    ForEach(week, id: \.date) { square($0.mark) }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: HabitDetailText.week(week, locale: locale)))
            }
        }
        // Twelve columns stay on the screen of a phone at the largest text sizes too.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// Rows of `columns` boxes, which shrink on a narrow screen instead of breaking the row.
    private func periods(_ periods: [HabitOverviewPeriod], unit: HabitUnit, columns: Int) -> some View {
        let width = CGFloat(columns) * 22 + CGFloat(columns - 1) * 5
        return Grid(horizontalSpacing: 5, verticalSpacing: 5) {
            ForEach(Array(stride(from: 0, to: periods.count, by: columns)), id: \.self) { row in
                GridRow {
                    ForEach(periods[row..<min(row + columns, periods.count)], id: \.start) {
                        periodBox($0, unit: unit)
                    }
                }
            }
        }
        .frame(minWidth: width * 0.7, idealWidth: width, maxWidth: width)
        // The ring of the running period reaches out of its box.
        .padding(3)
    }

    private func periodBox(_ period: HabitOverviewPeriod, unit: HabitUnit) -> some View {
        let text = HabitDetailText.period(period, unit: unit, locale: locale)
        let box = periodSquare(period)
            .aspectRatio(1, contentMode: .fit)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                Text(verbatim: HabitDetailText.spokenPeriod(period, unit: unit, locale: locale)))
        #if os(macOS)
        return box.help(Text(verbatim: text))
        #else
        let isShown = Binding(
            get: { shownPeriod == period.start },
            set: { if !$0, shownPeriod == period.start { shownPeriod = nil } })
        return Button {
            shownPeriod = period.start
        } label: {
            box
        }
        .buttonStyle(.plain)
        .popover(isPresented: isShown) {
            Text(verbatim: text)
                .font(palette.font(13 * scale))
                .padding(12)
                .presentationCompactAdaptation(.popover)
        }
        #endif
    }

    /// Met is dark, partly met light, not met gray with a dot, before the start only an outline.
    private func periodSquare(_ period: HabitOverviewPeriod) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        return ZStack {
            switch period.mark {
            case .met: shape.fill(palette.success)
            case .partlyMet: shape.fill(palette.success.opacity(0.4))
            case .notMet:
                shape.fill(palette.control)
                Circle().fill(palette.muted).frame(width: 4, height: 4)
            case .beforeStart:
                shape.strokeBorder(palette.muted.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            }
        }
        .overlay {
            if period.isRunning {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(palette.text, lineWidth: 2)
                    .padding(-3)
            }
        }
    }

    /// Done is filled, missed an outline with a cross, empty a small dot: told apart without the colors.
    private func square(_ mark: HabitOverviewDay.Mark) -> some View {
        let shape = RoundedRectangle(cornerRadius: 3, style: .continuous)
        return ZStack {
            switch mark {
            case .done: shape.fill(palette.success)
            case .missed:
                shape.strokeBorder(palette.danger, lineWidth: 1.5)
                AppIconView(.close, size: 8).foregroundStyle(palette.danger)
            case .empty:
                shape.fill(palette.control)
                Circle().fill(palette.muted).frame(width: 3, height: 3)
            case .future: Color.clear
            }
        }
        .frame(width: 13, height: 13)
    }

    private func statistics(_ statistics: HabitStatistics) -> some View {
        let figures = HabitDetailText.statistics(statistics)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 20) { ForEach(figures, id: \.label, content: figure) }
            VStack(alignment: .leading, spacing: 8) { ForEach(figures, id: \.label, content: figure) }
        }
    }

    private func figure(_ figure: HabitDetailText.Figure) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: figure.value).font(palette.font(19 * scale, .semibold))
            Text(verbatim: figure.label).font(palette.font(12 * scale)).foregroundStyle(palette.muted)
        }
        .accessibilityElement(children: .combine)
    }
}
