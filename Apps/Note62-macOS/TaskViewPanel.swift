import SharedUI
import SwiftUI
import TasksKit
import ThemeKit

/// A view of tasks in the middle column (docs/07 "Pohledy", docs/09): Today, Overdue, Upcoming, In Progress, No
/// Date, a tag and Done, with the filters folder, tag and priority over it. The tasks are edited right here (state,
/// due date, priority, text); every change goes into the note the task is from.
struct TaskViewPanel: View {
    let session: VaultSession
    let model: TaskViewModel
    @Environment(\.chrome) private var chrome
    @Environment(\.controlActiveState) private var controlActiveState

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
            header
            content
            if let failure = model.failure {
                FailureBar(failure: failure) { model.dismissFailure() }
            }
        }
        .background(chrome.background)
        .task(
            id: Trigger(
                index: session.indexRevision, day: session.dayRevision, kind: model.kind, doneDays: model.doneDays,
                stale: model.needsReload, roles: rolesKey)
        ) {
            await model.reload()
        }
        // A task completed here leaves the view when the window goes to the background or the view is left.
        .onChange(of: controlActiveState) {
            if controlActiveState == .inactive { model.flushPendingRemovals() }
        }
        .onDisappear { model.flushPendingRemovals() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TaskViewTitle.text(model.kind))
    }

    private var rolesKey: String {
        session.vault.folderRoles.assigned.map { "\($0.role.rawValue)=\($0.path)" }.joined(separator: ";")
    }

    /// "6 tasks"; the Today view lists the overdue tasks too, so it counts both ("6 today · 55 overdue").
    private var countText: LocalizedStringKey {
        model.overdueCount > 0
            ? "\(model.headerCount) today · \(model.overdueCount) overdue" : "\(model.headerCount) tasks"
    }

    // MARK: Header and filters

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                TaskViewTitle.text(model.kind)
                    .chromeFont(16, .semibold)
                    .foregroundStyle(chrome.text)
                    .accessibilityAddTraits(.isHeader)
                Text(countText)
                    .chromeFont(12)
                    .foregroundStyle(chrome.muted)
                    .monospacedDigit()
                Spacer(minLength: 0)
                GroupingPicker(model: model)
            }
            TaskFilterBar(model: model)
        }
        .padding(.horizontal, 20)
        .padding(.top, ContentMetrics.topInset)
        .padding(.bottom, 16)
    }

    @ViewBuilder private var content: some View {
        if !model.isLoaded {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.sections.isEmpty {
            empty
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.sections) { section in
                        TaskSectionHeader(
                            section: section, session: session, grouping: model.grouping,
                            showsTitle: section.kind != .all || section.bucket != nil)
                        ForEach(section.rows) { row in
                            TaskRowView(row: row, model: model)
                                .transition(.opacity)
                        }
                    }
                }
                .animation(.easeOut(duration: 0.25), value: model.sections.flatMap { $0.rows.map(\.id) })
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }
        }
    }

    @ViewBuilder private var empty: some View {
        if model.isFiltered {
            ContentUnavailableView {
                Label("No tasks match the filters", systemImage: "line.3.horizontal.decrease.circle")
            } actions: {
                Button("Clear Filters") { model.clearFilters() }
            }
        } else if model.kind == .today {
            ContentUnavailableView(
                "Nothing is burning today", systemImage: "checkmark.circle",
                description: Text("A task with a date looks like `- [ ] Call the plumber @2026-12-24`."))
        } else {
            ContentUnavailableView("No tasks here", systemImage: "checkmark.circle")
        }
    }
}

/// The names of the views.
enum TaskViewTitle {
    static func text(_ kind: TaskViewKind) -> Text {
        switch kind {
        case .today: Text("Today")
        case .overdue: Text("Overdue")
        case .upcoming: Text("Upcoming")
        case .inProgress: Text("In Progress")
        case .noDate: Text("No Date")
        case .done: Text("Done")
        case .byArea: Text("By Area")
        case .tag(let name): Text(verbatim: "#\(name)")
        }
    }

    /// The title of a tab that shows the view.
    static func string(_ kind: TaskViewKind) -> String {
        switch kind {
        case .today: String(localized: "Today")
        case .overdue: String(localized: "Overdue")
        case .upcoming: String(localized: "Upcoming")
        case .inProgress: String(localized: "In Progress")
        case .noDate: String(localized: "No Date")
        case .done: String(localized: "Done")
        case .byArea: String(localized: "By Area")
        case .tag(let name): "#\(name)"
        }
    }

    /// The small icon of the tab of a view.
    static func symbol(_ kind: TaskViewKind) -> String {
        switch kind {
        case .today: "star"
        case .overdue: "exclamationmark.circle"
        case .upcoming: "calendar.badge.clock"
        case .inProgress: "circle.lefthalf.filled"
        case .noDate: "tray"
        case .done: "checkmark.circle"
        case .byArea: "square.grid.2x2"
        case .tag: "number"
        }
    }
}

// MARK: - Filters

/// The chips over the list: folder, tag and priority (and the look back of the done view).
private struct TaskFilterBar: View {
    @Bindable var model: TaskViewModel
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 10) {
            FilterChip(title: model.folder.map { Text(verbatim: $0) } ?? Text("Folder"), isOn: model.folder != nil) {
                Button("All Folders") { model.folder = nil }
                if !model.folders.isEmpty { Divider() }
                ForEach(model.folders, id: \.self) { folder in
                    Toggle(
                        folder,
                        isOn: Binding(get: { model.folder == folder }, set: { model.folder = $0 ? folder : nil }))
                }
            }
            FilterChip(
                title: model.selectedTag.map { Text(verbatim: "#\($0)") } ?? Text("Tag"), isOn: model.selectedTag != nil
            ) {
                if case .tag = model.kind {
                } else {
                    Button("Any Tag") { model.selectedTag = nil }
                    if !model.tags.isEmpty { Divider() }
                }
                ForEach(tagChoices, id: \.self) { tag in
                    Toggle(
                        isOn: Binding(get: { model.selectedTag == tag }, set: { model.selectedTag = $0 ? tag : nil })
                    ) { Text(verbatim: "#\(tag)") }
                }
            }
            FilterChip(
                title: model.priority.map { Text(verbatim: $0.token) } ?? Text("Priority"), isOn: model.priority != nil
            ) {
                Button("Any Priority") { model.priority = nil }
                Divider()
                ForEach([TaskPriority.high, .medium, .low], id: \.self) { priority in
                    Toggle(
                        priority.token,
                        isOn: Binding(
                            get: { model.priority == priority }, set: { model.priority = $0 ? priority : nil }))
                }
            }
            if model.kind == .done {
                Picker("Look back", selection: $model.doneDays) {
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 150)
            }
            if model.isFiltered {
                Button("Clear") { model.clearFilters() }
                    .buttonStyle(.plain)
                    .chromeFont(12, .medium)
                    .foregroundStyle(chrome.accentText)
            }
            Spacer(minLength: 0)
        }
    }

    /// The tags to choose from; a view by tag keeps its own tag in the list, so it can be left for another one.
    private var tagChoices: [String] {
        var tags = model.tags
        if case .tag(let name) = model.kind, !tags.contains(name) { tags.insert(name, at: 0) }
        return tags
    }
}

/// A filter: a button with a menu in the one style of the app (`AppButtonStyle`); a filter that is on is tinted
/// with the accent.
private struct FilterChip<Content: View>: View {
    let title: Text
    let isOn: Bool
    @ViewBuilder let menu: Content
    @Environment(\.chrome) private var chrome

    var body: some View {
        Menu {
            menu
        } label: {
            HStack(spacing: 5) {
                title.lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(AppButtonStyle(isOn ? .selected : .secondary, palette: chrome))
        .fixedSize()
    }
}

// MARK: - Sections and failures

private struct TaskSectionHeader: View {
    let section: TaskViewSection
    let session: VaultSession
    let grouping: TaskGrouping?
    let showsTitle: Bool
    @Environment(\.chrome) private var chrome

    var body: some View {
        if showsTitle {
            Text(title)
                .chromeFont(11, .semibold)
                .tracking(0.66)
                .textCase(.uppercase)
                .foregroundStyle(section.kind == .overdue ? chrome.dangerText : chrome.muted)
                .padding(.top, 12)
                .padding(.bottom, 2)
                // A project below its area is indented.
                .padding(.leading, section.bucket?.parent == nil ? 0 : 14)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var title: String {
        if let bucket = section.bucket { return bucketTitle(bucket) }
        return switch section.kind {
        case .overdue: String(localized: "Overdue")
        case .today: String(localized: "Today")
        case .day(let date): TaskDates.date(date).map(session.taskTexts.day) ?? "\(date)"
        case .all: ""
        }
    }

    private func bucketTitle(_ bucket: TaskViewBucket) -> String {
        switch bucket.key {
        case .folder(let name), .project(let name): return name
        case .area(let name):
            return bucket.hasFolder ? name : String(localized: "\(name) (no folder)")
        case .unassigned:
            switch grouping {
            case .area: return String(localized: "No Area")
            case .project: return String(localized: "No Project")
            default: return String(localized: "Outside Folders")
            }
        }
    }
}

/// "Group by": nothing (the groups of the view), the top-level folder, the area or the project; remembered for
/// each kind of view.
private struct GroupingPicker: View {
    @Bindable var model: TaskViewModel
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 6) {
            Text("Group by")
                .chromeFont(12)
                .foregroundStyle(chrome.muted)
            AppPopup(
                options: [
                    (nil, Text("Nothing")), (TaskGrouping.topLevelFolder, Text("Folder")),
                    (TaskGrouping.area, Text("Area")), (TaskGrouping.project, Text("Project")),
                ],
                selection: $model.grouping)
        }
    }
}

private struct FailureBar: View {
    let failure: TaskEditFailure
    let dismiss: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(chrome.dangerText)
            Text(message).lineLimit(2)
            Spacer(minLength: 0)
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Dismiss"))
        }
        .chromeFont(12.5)
        .foregroundStyle(chrome.text)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(chrome.chrome)
        .overlay(alignment: .top) { Divider().overlay(chrome.border) }
    }

    private var message: LocalizedStringKey {
        switch failure {
        case .stale: "The note changed in the meantime. The view was read again, try the change once more."
        case .refused:
            "This change is not possible. A text cannot hold a date, priority or repeat; change them in their own fields."
        case .locking: "The note is being locked, so nothing was written."
        case .unavailable: "The note cannot be written."
        }
    }
}

/// Dates of tasks as `Date` and back (the calendar of the person, the day written in the note).
enum TaskDates {
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    /// Noon of the day, so that a day more or less is never in doubt.
    static func date(_ day: TaskDate) -> Date? {
        calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: 12))
    }

    static func day(_ date: Date) -> TaskDate? { TaskDate(date, in: .current) }
}
