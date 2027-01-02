import EditorKit
import Foundation
import IndexKit
import Observation
import TasksKit
import VaultKit
import ViewsKit

/// The fixed views of tasks shown in the middle column (docs/07, "Pohledy"): the ones of the sidebar.
public enum TaskViewKind: Hashable, Codable, Sendable {
    case today
    case overdue
    case upcoming
    case inProgress
    /// Tasks in state `[~]` (docs/07).
    case postponed
    case noDate
    /// Open and in-progress tasks with this tag (without `#`).
    case tag(String)
    case done
    /// All open and in-progress tasks (any date), by area by default (docs/07, "Oblasti, projekty a seskupení").
    case byArea
    /// Open and in-progress tasks that have a priority, in a group for each priority (docs/07, "Pohledy").
    case byPriority

    /// The name the grouping of the view is remembered under.
    var storageKey: String {
        switch self {
        case .today: "today"
        case .overdue: "overdue"
        case .upcoming: "upcoming"
        case .inProgress: "inProgress"
        case .postponed: "postponed"
        case .noDate: "noDate"
        case .tag: "tag"
        case .done: "done"
        case .byArea: "byArea"
        case .byPriority: "byPriority"
        }
    }

    var view: TaskView {
        switch self {
        case .today: .today
        case .overdue: .overdue
        case .upcoming: .upcoming
        case .inProgress: .inProgress
        case .postponed: .postponed
        case .noDate: .noDate
        case .tag: .tag
        case .done: .done
        // Not used by these two: they are the union of the open views, see `reload`.
        case .byArea, .byPriority: .inProgress
        }
    }
}

/// A task of a view with the note it is in.
public struct TaskViewRow: Identifiable, Hashable, Sendable {
    /// The identity of the task in the index (docs/07).
    public var id: String
    public var notePath: String
    /// The name of the note without `.md`.
    public var noteName: String
    /// 0-based line in the note.
    public var line: Int
    public var task: TaskItem
    public var subtaskCount: Int
    public var completedSubtaskCount: Int
    /// Open or in progress, and overdue: due before today, or today at a time that has come.
    public var isOverdue: Bool

    init(_ indexed: IndexedTask, context: TaskViewContext) {
        id = indexed.id
        notePath = indexed.notePath
        let name = VaultPath.name(of: indexed.notePath)
        noteName = name.hasSuffix(".md") ? String(name.dropLast(3)) : name
        line = indexed.line
        task = indexed.task
        subtaskCount = indexed.subtaskCount
        completedSubtaskCount = indexed.completedSubtaskCount
        let open = indexed.task.state == .open || indexed.task.state == .inProgress
        isOverdue = open && (indexed.task.due.map { context.isOverdue($0) } ?? false)
    }

    /// Whether the task can be moved to tomorrow: it is still to do (the swipe and the long press of the phone).
    public var offersTomorrow: Bool { task.state == .open || task.state == .inProgress }
}

/// The group of a grouped view: a folder, an area or a project.
public struct TaskViewBucket: Hashable, Sendable {
    public var key: TaskBucketKey
    /// For an area: whether a folder of the area exists (false for a `task_area` that names none).
    public var hasFolder: Bool
    /// For a project shown inside an area: the key of the area.
    public var parent: TaskBucketKey?
}

/// A group of the rows (Overdue, Today, a day of the upcoming view, or all of them).
public struct TaskViewSection: Identifiable, Hashable, Sendable {
    public var kind: TaskGroupKind
    public var rows: [TaskViewRow]
    /// Set when the view is grouped by folder, area or project; `kind` is `.all` then.
    public var bucket: TaskViewBucket?

    public init(kind: TaskGroupKind, rows: [TaskViewRow], bucket: TaskViewBucket? = nil) {
        self.kind = kind
        self.rows = rows
        self.bucket = bucket
    }

    public var id: String {
        if let bucket { return "bucket-\(bucket.parent.map { "\($0)" } ?? "")-\(bucket.key)" }
        return switch kind {
        case .overdue: "overdue"
        case .today: "today"
        case .day(let date): "day-\(date)"
        case .all: "all"
        case .priority(let priority): "priority-\(priority.rawValue)"
        }
    }
}

/// Why a change made in a view was not written.
public enum TaskEditFailure: Equatable, Sendable {
    /// The note changed since the view was made and the task is not where it was: the view is read again.
    case stale
    /// The task cannot be changed that way (for example a text with a date in it); the explanation is not localized.
    case refused(String)
    /// The note is being encrypted and is not changed meanwhile.
    case locking
    /// The note cannot be read or written.
    case unavailable
}

/// How many open tasks have a tag, for the sidebar.
public struct TaskTagCount: Hashable, Sendable, Identifiable {
    public var name: String
    public var count: Int
    public var id: String { name }
}

/// The state of a view of tasks (docs/07, "Pohledy", docs/09): the tasks of the view evaluated over the index, the
/// filters over them (folder, tag, priority) and the changes of a task, which are always written into the note it is
/// from (the open note through its editor, so unsaved changes are kept, any other note through ``ViewEditor``).
@MainActor
@Observable
public final class TaskViewModel {
    public private(set) var kind: TaskViewKind
    /// Only the notes in this folder (and its subfolders).
    public var folder: String? { didSet { if folder != oldValue { rebuild() } } }
    /// Only the tasks with this tag, for the views that are not a view by tag (that one has its tag in ``kind``).
    public var tagFilter: String? { didSet { if tagFilter != oldValue { rebuild() } } }
    public var priority: TaskPriority? { didSet { if priority != oldValue { rebuild() } } }
    /// The look back of the done view when it is opened (the sidebar counts the done tasks of it).
    public static let defaultDoneDays = 7
    /// The look back of the done view: 7 or 30 days.
    public var doneDays = TaskViewModel.defaultDoneDays {
        didSet {
            guard doneDays != oldValue else { return }
            needsReload = true
            session.setTaskDoneDays(doneDays)
        }
    }
    /// How the tasks are grouped: nil is the groups of the view itself (Overdue, Today, days). Remembered for each
    /// kind of view; the view by area starts grouped by area.
    public var grouping: TaskGrouping? {
        didSet {
            guard grouping != oldValue else { return }
            Self.storeGrouping(grouping, for: kind)
            rebuild()
        }
    }
    public private(set) var sections: [TaskViewSection] = []
    /// The folders of the notes that have a task in the view, for the filter (every folder on the way included).
    public private(set) var folders: [String] = []
    /// The tags of the tasks in the view.
    public private(set) var tags: [String] = []
    /// False until the first evaluation.
    public private(set) var isLoaded = false
    /// Why the last evaluation failed (the index could not be read); the view shows it instead of waiting forever.
    /// Cleared by the next evaluation that succeeds.
    public private(set) var loadFailure: String?
    /// The last change that was not written; the view shows it once and clears it with ``dismissFailure()``.
    public private(set) var failure: TaskEditFailure?
    /// Set when something that the query depends on changed and the owner has to call ``reload(now:)``.
    public private(set) var needsReload = false

    unowned let session: VaultSession
    @ObservationIgnored private var loaded: [IndexedTask] = []
    /// The group of every task of ``loaded`` and the order of the groups.
    @ObservationIgnored private var kinds: [String: TaskGroupKind] = [:]
    @ObservationIgnored private var order: [TaskGroupKind] = []
    @ObservationIgnored private var context: TaskViewContext?
    /// The `task_area` of the notes that have one (path to value), read with the tasks.
    @ObservationIgnored var taskAreas: [String: String] = [:]
    /// "Now", for tests.
    @ObservationIgnored var clock: () -> Date = { Date() }
    /// Starts the timer of a task that was just completed (see ``toggle(_:)``); tests replace it by one they drive.
    @ObservationIgnored var scheduler: TaskRemovalScheduler = TaskViewModel.defaultScheduler
    /// The tasks completed in the view that stay in it until they expire or ``flushPendingRemovals()``.
    @ObservationIgnored var lingering: [String: LingeringTask] = [:]
    /// Completed tasks that left the view but that the index may still report as open (it follows the file a
    /// moment later); they stay hidden until it has caught up.
    @ObservationIgnored var departed: Set<String> = []

    /// A view of tasks that is not in a tab of the session (the phone shows one in its own tab).
    public init(session: VaultSession, kind: TaskViewKind) {
        self.session = session
        self.kind = kind
        // A view opened later starts with the look back chosen before, the one the sidebar counts.
        doneDays = session.taskDoneDays
        grouping = Self.storedGrouping(for: kind)
    }

    // MARK: Grouping choice

    private static func groupingKey(_ kind: TaskViewKind) -> String { "taskGrouping." + kind.storageKey }

    /// The remembered grouping of a kind of view; the view by area starts with the areas.
    static func storedGrouping(for kind: TaskViewKind, defaults: UserDefaults = .standard) -> TaskGrouping? {
        if let raw = defaults.string(forKey: groupingKey(kind)) { return TaskGrouping(rawValue: raw) }
        return kind == .byArea ? .area : nil
    }

    static func storeGrouping(_ grouping: TaskGrouping?, for kind: TaskViewKind, defaults: UserDefaults = .standard) {
        defaults.set(grouping?.rawValue ?? "none", forKey: groupingKey(kind))
    }

    // MARK: Showing

    /// Shows another view; the filters start again.
    public func select(_ kind: TaskViewKind) {
        guard kind != self.kind else { return }
        self.kind = kind
        grouping = Self.storedGrouping(for: kind)
        folder = nil
        tagFilter = nil
        priority = nil
        dropLingering()
        loaded = []
        sections = []
        isLoaded = false
        needsReload = true
        // The tab of the view shows what the view shows now (its title, its place in the history).
        session.taskViewKindDidChange(to: kind)
    }

    /// The tag that the filter shows: the one of a view by tag, else the filter.
    public var selectedTag: String? {
        get { if case .tag(let name) = kind { name } else { tagFilter } }
        set {
            if case .tag = kind {
                if let newValue { select(.tag(newValue)) }
            } else {
                tagFilter = newValue
            }
        }
    }

    /// The button of the failure: opens the index again when it could not be opened, else reads the view again.
    public func retry() async {
        if session.retryIndexing() {
            loadFailure = nil
            return
        }
        await reload()
    }

    /// Evaluates the view over the index again (after a change of the index, of the day, or of ``doneDays``).
    public func reload(now: Date? = nil) async {
        let date = now ?? clock()
        // An index whose file was replaced on disk is opened again; the session reloads the view when it is ready.
        if session.recoverIndexIfReplaced() { return }
        guard let index = session.index else {
            // The index could not be opened (again): the view says so instead of waiting for it.
            if case .failed(let message) = session.indexState { loadFailure = message }
            return
        }
        guard let context = TaskViewContext(now: date, timeZone: .current) else { return }
        var query = TaskQuery(view: kind.view)
        if case .tag(let name) = kind { query.tag = name }
        query.doneDays = doneDays
        needsReload = false
        let requested = kind
        let groups: [(kind: TaskGroupKind, tasks: [IndexedTask])]
        do {
            if kind == .byArea {
                let all = try await Self.openTasks(index, context: context)
                guard requested == kind else { return }
                groups = [(.all, all)]
            } else if kind == .byPriority {
                let all = try await Self.openTasks(index, context: context)
                guard requested == kind else { return }
                groups = Self.priorityGroups(all)
            } else {
                let found = try await index.tasks(query, context: context)
                guard requested == kind else { return }
                groups = found.map { ($0.kind, $0.tasks) }
            }
        } catch {
            guard requested == kind else { return }
            if session.recoverIndexIfReplaced() { return }
            loadFailure = (error as NSError).localizedDescription
            return
        }
        loadFailure = nil
        let areas = await session.taskAreaProperties()
        guard requested == kind else { return }
        taskAreas = areas
        self.context = context
        // A locked note shows nothing of itself, its tasks included (docs/16).
        let tasks = groups.flatMap(\.tasks).filter { !session.isLockedPath($0.notePath) }
        let groupOf = Dictionary(
            groups.flatMap { group in group.tasks.map { ($0.id, group.kind) } }, uniquingKeysWith: { first, _ in first }
        )
        loaded = tasks
        kinds = groupOf
        order = groups.map(\.kind)
        isLoaded = true
        // A task that was reopened is back in the index: its row is the real one again.
        let ids = Set(tasks.map(\.id))
        lingering = lingering.filter { !($0.value.isReverted && ids.contains($0.key)) }
        departed.formIntersection(ids)
        rebuild()
    }

    func rebuild() {
        var folderSet: Set<String> = []
        var tagSet: [String: String] = [:]
        for task in loaded {
            var parent = VaultPath.parent(of: task.notePath)
            while !parent.isEmpty {
                folderSet.insert(parent)
                parent = VaultPath.parent(of: parent)
            }
            for name in task.task.tags where tagSet[TagKey.of(name)] == nil { tagSet[TagKey.of(name)] = name }
        }
        folders = folderSet.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        tags = tagSet.values.sorted { $0.localizedStandardCompare($1) == .orderedAscending }

        guard let context else {
            sections = []
            return
        }
        let shown = Self.filter(loaded, folder: folder, tag: tagFilter, priority: priority)
            .filter { !departed.contains($0.id) }
        let built =
            grouping.map { groupedSections(shown, by: $0, context: context) }
            ?? order.compactMap { groupKind in
                let rows = shown.filter { kinds[$0.id] == groupKind }.map { TaskViewRow($0, context: context) }
                return rows.isEmpty ? nil : TaskViewSection(kind: groupKind, rows: rows)
            }
        sections = mergingLingering(into: built)
    }

    /// The tasks that pass the filters, in their order. A folder holds its subfolders (a path from the root of the
    /// vault, compared case-sensitively and in NFC, like the folder of a `tasks` block), a tag is compared by ``TagKey`` (without regard to case),
    /// a priority is an exact match.
    static func filter(
        _ tasks: [IndexedTask], folder: String?, tag: String?, priority: TaskPriority?
    ) -> [IndexedTask] {
        let passes = matcher(folder: folder, tag: tag, priority: priority)
        return tasks.filter { passes($0.notePath, $0.task) }
    }

    /// The test of ``filter(_:folder:tag:priority:)`` for one task (the path of its note and the task).
    static func matcher(
        folder: String?, tag: String?, priority: TaskPriority?
    ) -> (String, TaskItem) -> Bool {
        let prefix: String? = folder.flatMap { folder in
            let trimmed = folder.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
            return trimmed.isEmpty ? nil : trimmed.precomposedStringWithCanonicalMapping + "/"
        }
        let wanted = tag.map(TagKey.of)
        return { path, task in
            if let prefix, !path.precomposedStringWithCanonicalMapping.hasPrefix(prefix) { return false }
            if let wanted, !task.tags.contains(where: { TagKey.of($0) == wanted }) { return false }
            if let priority, task.priority != priority { return false }
            return true
        }
    }

    /// How many tasks the view shows (after the filters).
    public var count: Int { sections.reduce(0) { $0 + $1.rows.count } }

    /// The number in the header. It is the number of the sidebar badge (docs/09): the Today view shows the
    /// overdue tasks too, but the badge and the header count only the tasks due today.
    public var headerCount: Int {
        guard kind == .today else { return count }
        if grouping != nil { return sections.reduce(0) { $0 + $1.rows.filter { !$0.isOverdue }.count } }
        return sections.filter { $0.kind == .today }.reduce(0) { $0 + $1.rows.count }
    }

    /// How many tasks of the Today view are overdue (they are listed above the ones due today; 0 in other views).
    public var overdueCount: Int {
        guard kind == .today else { return 0 }
        if grouping != nil { return sections.reduce(0) { $0 + $1.rows.filter(\.isOverdue).count } }
        return sections.filter { $0.kind == .overdue }.reduce(0) { $0 + $1.rows.count }
    }

    /// Whether a filter is on.
    public var isFiltered: Bool { folder != nil || tagFilter != nil || priority != nil }

    public func clearFilters() {
        folder = nil
        tagFilter = nil
        priority = nil
    }

    // MARK: Changing a task

    public func dismissFailure() { failure = nil }

    /// A click on the circle: open or in progress becomes done (a repeating task gets its next occurrence, like with
    /// ⌘Enter), done or cancelled becomes open. The file is written at once, but a task that was completed stays in
    /// the view as done for ``lingerDelay`` seconds (or until ``flushPendingRemovals()``); a click on it meanwhile
    /// reopens it. A repeating task leaves at once (it is replaced by its next occurrence).
    public func toggle(_ row: TaskViewRow) {
        if lingering[row.id] != nil {
            revertLingering(row.id)
            return
        }
        let open = row.task.state == .open || row.task.state == .inProgress
        guard open, row.task.recurrence == nil, let day = TaskDate(clock(), in: .current) else {
            setState(open ? .done : .open, of: row)
            return
        }
        if apply(.setState(.done, today: day), to: row) { startLingering(row, completedOn: day) }
    }

    public func setState(_ state: TaskState, of row: TaskViewRow) {
        guard let day = TaskDate(clock(), in: .current) else { return }
        apply(.setState(state, today: day), to: row)
    }

    /// Completes an open or in-progress task (a swipe): like a click on its circle, but a closed task is left alone.
    public func complete(_ row: TaskViewRow) {
        guard row.task.state == .open || row.task.state == .inProgress else { return }
        toggle(row)
    }

    /// Moves the due date of the task to tomorrow (a swipe); the time of the day stays.
    public func postponeToTomorrow(_ row: TaskViewRow) {
        guard let today = TaskDate(clock(), in: .current), let tomorrow = today.adding(days: 1) else { return }
        setDue(TaskDue(date: tomorrow, time: row.task.due?.time), of: row)
    }

    public func setDue(_ due: TaskDue?, of row: TaskViewRow) { apply(.setDue(due), to: row) }

    public func setPriority(_ priority: TaskPriority?, of row: TaskViewRow) { apply(.setPriority(priority), to: row) }

    /// Sets, changes or (nil) removes the repeat of the task (`every week`).
    public func setRecurrence(_ recurrence: TaskRecurrence?, of row: TaskViewRow) {
        apply(.setRecurrence(recurrence), to: row)
    }

    /// The date picker of the row with its Repeat row: the due date and the repeat in one edit. From "Custom…" of
    /// the Repeat menu (`fromRepeatMenu`) a task without a due date gets one only when a day other than today, or a
    /// time, was chosen, as after a click on the recurrence in the editor (docs/07).
    public func setSchedule(_ value: DatePickerValue, of row: TaskViewRow, fromRepeatMenu: Bool = false) {
        var due: TaskDue? = TaskDue(date: value.date, time: value.time)
        if fromRepeatMenu, let today = TaskDate(clock(), in: .current) {
            due = RecurrenceMenuState.due(for: value, replacing: row.task.due, today: today)
        }
        apply(.setSchedule(due: due, recurrence: value.recurrence), to: row)
    }

    /// Replaces the text of the task (its tags stay, a `#tag` in the new text adds one).
    public func setText(_ text: String, of row: TaskViewRow) { apply(.setText(text), to: row) }

    /// Opens the note with the caret on the line of the task.
    public func open(_ row: TaskViewRow) { session.openTask(row) }

    /// Writes the change; returns whether the note was changed.
    @discardableResult
    func apply(_ change: TaskChange, to row: TaskViewRow, keepsLingering: Bool = false) -> Bool {
        failure = nil
        do {
            let changed = try session.editTask(
                inNote: row.notePath, line: .disk(DiskLine(row.line)), source: row.task.source, change: change)
            // The edit of the open note is in its editor only; it is written now, so that the index (which reads
            // the files) and with it the view follow the change.
            let key = VaultPath.normalized(row.notePath)
            let editors = ([session.openNote] + session.unsavedClosedNotes.map(Optional.some)).compactMap { $0 }
                .filter { VaultPath.normalized($0.path) == key }
            if changed { for editor in editors { editor.flushNow() } }
            // The write can fail (a full disk, a file that is not writable): the edit is only in the editor then (the
            // open one or one kept after a failed write), and the save indicator is not shown while a view is, so
            // the panel has to say it.
            if changed, editors.contains(where: { $0.editor.isDirty }) { failure = .unavailable }
            // The row held for a completed task is out of date now; the index (and the file) are the truth.
            if changed, !keepsLingering, let entry = lingering.removeValue(forKey: row.id) {
                entry.cancel()
                needsReload = true
                rebuild()
            }
            return changed
        } catch let error as ViewEditError {
            switch error {
            case .noteBeingLocked:
                failure = .locking
                needsReload = true
            case .stale, .taskNotFound:
                failure = .stale
                needsReload = true
            case .taskEditFailed(let message):
                failure = .refused(message)
            default:
                failure = .refused(String(describing: error))
            }
        } catch {
            failure = .unavailable
        }
        return false
    }
}

extension VaultSession {
    /// The text of the task of `row` with its links shown by their labels; a link that points nowhere is its label.
    public func textParts(of row: TaskViewRow) -> [TaskTextPart] {
        TaskTextParts.parts(of: row.task.text) { resolve($0, from: row.notePath) != nil }
    }

    /// Opens the note of `row` at the line of the task, or what `link` in its text points to, as a ⌘-click in the note
    /// would.
    public func openTask(_ row: TaskViewRow, link: EditorLink? = nil) {
        if let link {
            _ = openLink(link, from: row.notePath, inNewTab: false)
        } else {
            open(row.notePath, line: .disk(DiskLine(row.line)))
        }
    }
}

extension TaskViewModel {
    /// The text of the task of `row` with its links shown by their labels; a link that points nowhere is its label.
    public func textParts(of row: TaskViewRow) -> [TaskTextPart] {
        session.textParts(of: row)
    }

    /// Opens what a link in the text of the task of `row` points to, as a ⌘-click in the note would.
    public func openLink(_ link: EditorLink, of row: TaskViewRow) {
        session.openTask(row, link: link)
    }

    /// The same from a list of the phone or the tablet (`openFromList`). `true` when a note is open now, which the
    /// list then shows; a file opens over the list.
    public func openLinkFromList(_ link: EditorLink, of row: TaskViewRow, besideList: Bool) -> Bool {
        guard let path = session.resolve(link, from: row.notePath)?.path,
            let item = session.root.item(at: path), item.kind == .note
        else {
            openLink(link, of: row)
            return false
        }
        session.openFromList(item.id, besideList: besideList) { openLink(link, of: row) }
        return session.openNotePath.map(VaultPath.normalized) == VaultPath.normalized(item.id)
    }
}
