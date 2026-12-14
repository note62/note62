import Foundation
import IndexKit
import TasksKit
import VaultKit

extension VaultSession {
    /// The areas and projects of the vault: the folders of the roles and the names of the areas that exist.
    func taskAreaResolver() -> TaskAreaResolver {
        TaskAreaResolver(
            areasFolder: vault.folder(for: .areas), projectsFolder: vault.folder(for: .projects),
            knownAreas: vault.subfolderNames(of: .areas))
    }

    /// The `task_area` property of every note that has one (docs/07), by path, read from the frontmatter in the index.
    func taskAreaProperties() async -> [String: String] {
        guard let index, let notes = try? await index.notes() else { return [:] }
        var result: [String: String] = [:]
        for note in notes {
            // Cheap test first: most notes have no such property.
            guard let json = note.frontmatterJSON, json.contains("task_area"),
                let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
                let value = object["task_area"] as? String
            else { continue }
            result[note.path] = value
        }
        return result
    }
}

extension TaskViewModel {
    /// The open and in-progress tasks of any date: the union of the views that hold them, in the order of the views
    /// (due date, priority, note, line).
    static func openTasks(_ index: VaultIndex, context: TaskViewContext) async -> [IndexedTask]? {
        var later = TaskQuery(view: .upcoming)
        later.upcomingDays = 4_000_000  // up to the last day of the calendar
        var seen: Set<String> = []
        var tasks: [IndexedTask] = []
        for query in [TaskQuery(view: .today), later, TaskQuery(view: .noDate), TaskQuery(view: .inProgress)] {
            guard let groups = try? await index.tasks(query, context: context) else { return nil }
            for task in groups.flatMap(\.tasks) where seen.insert(task.id).inserted { tasks.append(task) }
        }
        tasks.sort(by: orderedBefore)
        return tasks
    }

    /// The tasks that have a priority, in a group for each of them, high first; a priority without tasks has no
    /// group. The order inside a group is the one of `tasks`.
    static func priorityGroups(_ tasks: [IndexedTask]) -> [(kind: TaskGroupKind, tasks: [IndexedTask])] {
        [TaskPriority.high, .medium, .low].compactMap { priority in
            let own = tasks.filter { $0.task.priority == priority }
            return own.isEmpty ? nil : (.priority(priority), own)
        }
    }

    /// Due date (none last), priority (high first, none last), note path, line: the order of the views (docs/07).
    static func orderedBefore(_ lhs: IndexedTask, _ rhs: IndexedTask) -> Bool {
        let (a, b) = (lhs.task, rhs.task)
        if a.due != b.due {
            switch (a.due, b.due) {
            case (nil, _): return false
            case (_, nil): return true
            case (let left?, let right?): return left < right
            }
        }
        if a.priority != b.priority {
            switch (a.priority, b.priority) {
            case (nil, _): return false
            case (_, nil): return true
            case (let left?, let right?): return left > right
            }
        }
        if lhs.notePath != rhs.notePath { return lhs.notePath < rhs.notePath }
        return lhs.line < rhs.line
    }

    /// The sections of the view grouped by folder, area or project. In the view by area the projects of an area are
    /// sections of their own below it (docs/07).
    func groupedSections(
        _ tasks: [IndexedTask], by grouping: TaskGrouping, context: TaskViewContext
    ) -> [TaskViewSection] {
        // The grouping gives back entries; a task is found again by its note and text, in the order it came in.
        var rows: [String: [TaskViewRow]] = [:]
        var entries: [TaskEntry] = []
        for task in tasks {
            let row = TaskViewRow(task, context: context)
            rows[Self.entryKey(task.notePath, task.task.source), default: []].append(row)
            entries.append(TaskEntry(notePath: task.notePath, task: task.task))
        }
        let areas = taskAreas
        let withProjects = kind == .byArea && grouping == .area
        let buckets = session.taskAreaResolver().group(
            entries, by: grouping, projectsWithinAreas: withProjects, taskArea: { areas[$0] })
        func take(_ bucket: TaskBucket) -> [TaskViewRow] {
            bucket.entries.compactMap { entry in
                let key = Self.entryKey(entry.notePath, entry.task.source)
                guard var list = rows[key], !list.isEmpty else { return nil }
                let row = list.removeFirst()
                rows[key] = list
                return row
            }
        }
        var sections: [TaskViewSection] = []
        for bucket in buckets {
            let own = TaskViewBucket(key: bucket.key, hasFolder: bucket.hasFolder, parent: nil)
            guard withProjects, !bucket.subgroups.isEmpty else {
                sections.append(TaskViewSection(kind: .all, rows: take(bucket), bucket: own))
                continue
            }
            // The tasks of the area that belong to no project come right under its title.
            let loose = bucket.subgroups.first { $0.key == .unassigned }
            sections.append(TaskViewSection(kind: .all, rows: loose.map(take) ?? [], bucket: own))
            for sub in bucket.subgroups where sub.key != .unassigned {
                let nested = TaskViewBucket(key: sub.key, hasFolder: true, parent: bucket.key)
                sections.append(TaskViewSection(kind: .all, rows: take(sub), bucket: nested))
            }
        }
        return sections
    }

    private static func entryKey(_ path: String, _ source: String) -> String { path + "\u{0}" + source }

    /// The index in `sections` where a completed task that is held in a grouped view belongs: the section of its
    /// folder, area or project (nil when the view is not grouped or has no such section).
    func groupedSectionIndex(for row: TaskViewRow, in sections: [TaskViewSection]) -> Int? {
        guard let grouping else { return nil }
        let placement = session.taskAreaResolver().placement(ofNote: row.notePath, taskArea: taskAreas[row.notePath])
        let wanted: String
        switch grouping {
        case .topLevelFolder: wanted = placement.topLevelFolder ?? ""
        case .project: wanted = placement.project ?? ""
        case .area: wanted = placement.area?.name ?? ""
        }
        func same(_ key: TaskBucketKey) -> Bool {
            let name: String
            switch key {
            case .folder(let value), .project(let value), .area(let value): name = value
            case .unassigned: name = ""
            }
            // Areas may differ in letter case (the grouping merges them), folders and projects do not.
            return grouping == .area
                ? name.precomposedStringWithCanonicalMapping.lowercased()
                    == wanted.precomposedStringWithCanonicalMapping.lowercased()
                : name == wanted.precomposedStringWithCanonicalMapping
        }
        // In the view by area the projects have sections of their own below their area: a task of a project goes
        // back to that one (and to its area only when the project has no section).
        if kind == .byArea, grouping == .area, let project = placement.project, !project.isEmpty {
            let nested = sections.firstIndex { section in
                guard let bucket = section.bucket, let parent = bucket.parent, bucket.key == .project(project)
                else { return false }
                return same(parent)
            }
            if let nested { return nested }
        }
        return sections.firstIndex { $0.bucket?.parent == nil && ($0.bucket.map { same($0.key) } ?? false) }
    }
}
