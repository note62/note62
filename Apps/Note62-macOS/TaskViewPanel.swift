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
        session.vault.folderRoles.fingerprint
    }

    /// "6 tasks"; the Today view lists the overdue tasks too, so it counts both ("6 today · 55 overdue").
    private var countText: LocalizedStringKey {
        model.overdueCount > 0
            ? "\(model.headerCount) today · \(model.overdueCount) overdue" : "\(model.headerCount) tasks"
    }

    // MARK: Header and filters

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            TitleAndChoice {
                TaskViewTitle.text(model.kind)
                    .chromeFont(16, .semibold)
                    .foregroundStyle(chrome.text)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text(countText)
                    .chromeFont(12)
                    .foregroundStyle(chrome.muted)
                    .monospacedDigit()
                    .lineLimit(1)
            } choice: { showsLabel in
                GroupingPicker(model: model, showsLabel: showsLabel)
            }
            TaskFilterBar(model: model)
        }
        .padding(.horizontal, 20)
        .padding(.top, ContentMetrics.topInset)
        .padding(.bottom, 16)
    }

    @ViewBuilder private var content: some View {
        if let failure = model.loadFailure {
            ContentUnavailableView {
                Text("The tasks can’t be loaded")
            } description: {
                Text(failure)
            } actions: {
                Button("Try Again") { Task { await model.retry() } }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !model.isLoaded {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.sections.isEmpty, !showsHabits {
            // Without the frame the empty state hugs its text and the header slides to the middle.
            empty.frame(maxWidth: .infinity, maxHeight: .infinity)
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
                    if model.kind == .today { TodayHabitsSection(session: session) }
                }
                .animation(.easeOut(duration: 0.25), value: model.sections.flatMap { $0.rows.map(\.id) })
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }
        }
    }

    /// Today also lists the habits still to do, under the tasks.
    private var showsHabits: Bool {
        model.kind == .today && (!session.todaysHabits.isEmpty || session.habitFailure != nil)
    }

    @ViewBuilder private var empty: some View {
        if model.isFiltered {
            ContentUnavailableView {
                Label("No tasks match the filters", icon: .filter)
            } actions: {
                Button("Clear Filters") { model.clearFilters() }
                    .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
            }
        } else if model.kind == .today {
            ContentUnavailableView(
                "Nothing is burning today", icon: .tasks,
                description: Text("A task with a date looks like `- [ ] Call the plumber @2026-12-24`."))
        } else {
            ContentUnavailableView("No tasks here", icon: .tasks)
        }
    }
}

// MARK: - Filters

/// The chips over the list: folder, tag and priority (and the look back of the done view), in more rows when they do
/// not fit (#1579).
private struct TaskFilterBar: View {
    @Bindable var model: TaskViewModel
    @Environment(\.chrome) private var chrome

    var body: some View {
        FlowRows(spacing: 10, rowSpacing: 8, isCentered: true) {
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
                AppSegmentedControl(
                    options: [(7, Text("7 days")), (30, Text("30 days"))], selection: $model.doneDays)
            }
            if model.isFiltered {
                Button("filters.clear") { model.clearFilters() }
                    .buttonStyle(AppButtonStyle(.text, palette: chrome))
            }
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
                AppIconView(.chevronDown, size: 9)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(AppButtonStyle(isOn ? .selected : .secondary, palette: chrome))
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
                .foregroundStyle(section.kind == .overdue ? chrome.dangerText : chrome.sectionHeading)
                .padding(.top, 12)
                .padding(.bottom, 2)
                // A project below its area is indented.
                .padding(.leading, section.bucket?.parent == nil ? 0 : 14)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var title: String { section.title(grouping: grouping, dayText: session.taskTexts.day) }
}

/// "Group by": nothing (the groups of the view), the top-level folder, the area or the project; remembered for
/// each kind of view. Without the label its name is the tooltip.
private struct GroupingPicker: View {
    @Bindable var model: TaskViewModel
    let showsLabel: Bool
    @Environment(\.chrome) private var chrome

    var body: some View {
        if showsLabel {
            HStack(spacing: 6) {
                Text("Group by")
                    .chromeFont(12)
                    .foregroundStyle(chrome.muted)
                    .lineLimit(1)
                popup
            }
        } else {
            popup
                .help("Group by")
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Text("Group by"))
        }
    }

    private var popup: some View {
        AppPopup(
            options: [
                (nil, Text("Nothing")), (TaskGrouping.topLevelFolder, Text("Folder")),
                (TaskGrouping.area, Text("Area")), (TaskGrouping.project, Text("Project")),
            ],
            selection: $model.grouping)
    }
}

private struct FailureBar: View {
    let failure: TaskEditFailure
    let dismiss: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 8) {
            AppIconView(.alert).foregroundStyle(chrome.dangerText)
            Text(verbatim: message).lineLimit(2)
            Spacer(minLength: 0)
            AppIconButton(.close, label: "Dismiss", action: dismiss)
        }
        .chromeFont(12.5)
        .foregroundStyle(chrome.text)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(chrome.chrome)
        .overlay(alignment: .top) { ThinDivider(palette: chrome) }
    }

    private var message: String { TaskEditFailureText.message(failure) }
}
