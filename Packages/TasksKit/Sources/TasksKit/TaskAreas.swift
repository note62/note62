import Foundation

/// How the task views group tasks (docs/07, "Oblasti, projekty a seskupení").
public enum TaskGrouping: String, Sendable, Hashable, CaseIterable {
    /// By the first folder of the note's path; works without any setup.
    case topLevelFolder
    /// By area: the `task_area` property of the note, else the subfolder of the folder with the role "areas".
    case area
    /// By project: the subfolder of the folder with the role "projects".
    case project
}

/// The area a note's tasks belong to.
public struct TaskAreaAssignment: Sendable, Hashable {
    /// The name of the area. When it matches an existing area folder, the spelling of the folder.
    public var name: String
    /// True when the area comes from the `task_area` property (it wins over the folder).
    public var fromProperty: Bool
    /// True when a folder of this area exists. False for a `task_area` that names no existing area (a typo, or a
    /// folder that is not there yet); the tasks are kept under that name.
    public var hasFolder: Bool

    public init(name: String, fromProperty: Bool, hasFolder: Bool) {
        self.name = name
        self.fromProperty = fromProperty
        self.hasFolder = hasFolder
    }
}

/// Where a note's tasks sit: area, project and first folder.
public struct TaskPlacement: Sendable, Hashable {
    public var area: TaskAreaAssignment?
    /// Name of the project subfolder, if the note is in one.
    public var project: String?
    /// First folder of the note's path; nil for a note at the vault root.
    public var topLevelFolder: String?

    public init(area: TaskAreaAssignment? = nil, project: String? = nil, topLevelFolder: String? = nil) {
        self.area = area
        self.project = project
        self.topLevelFolder = topLevelFolder
    }
}

/// Which group a bucket stands for.
public enum TaskBucketKey: Sendable, Hashable {
    /// A top-level folder.
    case folder(String)
    case area(String)
    case project(String)
    /// Tasks without a folder (notes at the vault root), without an area or without a project; always last.
    case unassigned
}

/// A group of tasks of a grouping.
public struct TaskBucket: Sendable, Hashable {
    public var key: TaskBucketKey
    /// All tasks of the group, in the order they came.
    public var entries: [TaskEntry]
    /// For an area group of ``TaskAreaResolver/group(_:by:projectsWithinAreas:taskArea:)`` with projects: the same
    /// tasks divided by project. Empty otherwise.
    public var subgroups: [TaskBucket]
    /// For an area group: whether a folder of the area exists. Always true for the other groups.
    public var hasFolder: Bool

    public init(key: TaskBucketKey, entries: [TaskEntry], subgroups: [TaskBucket] = [], hasFolder: Bool = true) {
        self.key = key
        self.entries = entries
        self.subgroups = subgroups
        self.hasFolder = hasFolder
    }
}

/// Finds the area and the project of a note and groups tasks by them. Pure functions: the folders of the roles
/// (`VaultKit`'s `FolderRoles`) and the `task_area` of each note are passed in.
public struct TaskAreaResolver: Sendable, Hashable {
    /// Folder with the role "areas" (vault path), if the vault has one.
    public var areasFolder: String?
    /// Folder with the role "projects" (vault path), if the vault has one.
    public var projectsFolder: String?
    /// Names of the existing area folders; a `task_area` is matched to them without regard to letter case.
    public var knownAreas: [String]

    public init(areasFolder: String? = nil, projectsFolder: String? = nil, knownAreas: [String] = []) {
        self.areasFolder = areasFolder
        self.projectsFolder = projectsFolder
        self.knownAreas = knownAreas
    }

    // MARK: Placement

    /// The placement of a note. `taskArea` is the value of the `task_area` property (nil when there is none).
    public func placement(ofNote notePath: String, taskArea: String?) -> TaskPlacement {
        let parts = Self.components(notePath)
        var placement = TaskPlacement(topLevelFolder: parts.count >= 2 ? parts[0] : nil)
        if let project = Self.subfolder(of: projectsFolder, in: parts) { placement.project = project }
        if let property = Self.cleaned(taskArea) {
            let known = knownAreas.first { Self.folded($0) == Self.folded(property) }
            placement.area = TaskAreaAssignment(
                name: known.map(Self.normalized) ?? property, fromProperty: true, hasFolder: known != nil)
        } else if let folder = Self.subfolder(of: areasFolder, in: parts) {
            placement.area = TaskAreaAssignment(name: folder, fromProperty: false, hasFolder: true)
        }
        return placement
    }

    // MARK: Grouping

    /// Groups tasks. `taskArea` gives the `task_area` of a note path; it is asked once per note and only for
    /// `.area`. Groups are ordered by name (letter case ignored), the group without an area, project or folder is
    /// last, empty groups do not exist and the tasks keep their order. With `projectsWithinAreas` every area group
    /// also carries ``TaskBucket/subgroups`` by project (tasks without a project last).
    public func group(
        _ entries: [TaskEntry], by grouping: TaskGrouping, projectsWithinAreas: Bool = false,
        taskArea: (String) -> String? = { _ in nil }
    ) -> [TaskBucket] {
        var cache: [String: TaskPlacement] = [:]
        func placement(of entry: TaskEntry) -> TaskPlacement {
            if let cached = cache[entry.notePath] { return cached }
            let result = self.placement(
                ofNote: entry.notePath, taskArea: grouping == .area ? taskArea(entry.notePath) : nil)
            cache[entry.notePath] = result
            return result
        }
        switch grouping {
        case .topLevelFolder:
            return Self.buckets(entries) { entry in
                placement(of: entry).topLevelFolder.map { (.folder(Self.normalized($0)), true) }
            }
        case .project:
            return Self.buckets(entries) { entry in
                placement(of: entry).project.map { (.project(Self.normalized($0)), true) }
            }
        case .area:
            var areas = Self.buckets(entries) { entry in
                placement(of: entry).area.map { (.area(Self.normalized($0.name)), $0.hasFolder) }
            }
            if projectsWithinAreas {
                for index in areas.indices {
                    areas[index].subgroups = Self.buckets(areas[index].entries) { entry in
                        placement(of: entry).project.map { (.project(Self.normalized($0)), true) }
                    }
                }
            }
            return areas
        }
    }

    /// Splits tasks into buckets by `key` (nil means unassigned). Area names are the same group when they differ
    /// only in letter case; the first spelling is kept.
    private static func buckets(
        _ entries: [TaskEntry], key: (TaskEntry) -> (TaskBucketKey, Bool)?
    ) -> [TaskBucket] {
        var order: [String] = []
        var byIdentity: [String: TaskBucket] = [:]
        for entry in entries {
            let (bucketKey, hasFolder) = key(entry) ?? (.unassigned, true)
            let identity = identity(of: bucketKey)
            if byIdentity[identity] == nil {
                order.append(identity)
                byIdentity[identity] = TaskBucket(key: bucketKey, entries: [], hasFolder: hasFolder)
            }
            byIdentity[identity]?.entries.append(entry)
            // One task backed by a folder is enough, whatever order the tasks come in.
            if hasFolder { byIdentity[identity]?.hasFolder = true }
        }
        let buckets = order.compactMap { byIdentity[$0] }
        return buckets.sorted { lhs, rhs in
            switch (lhs.key, rhs.key) {
            case (.unassigned, .unassigned): return false
            case (.unassigned, _): return false
            case (_, .unassigned): return true
            default:
                let (a, b) = (name(of: lhs.key), name(of: rhs.key))
                let (fa, fb) = (folded(a), folded(b))
                return fa == fb ? a.unicodeScalars.lexicographicallyPrecedes(b.unicodeScalars) : fa < fb
            }
        }
    }

    private static func identity(of key: TaskBucketKey) -> String {
        switch key {
        case .folder(let name): "f:" + name
        case .project(let name): "p:" + name
        case .area(let name): "a:" + folded(name)
        case .unassigned: "-"
        }
    }

    private static func name(of key: TaskBucketKey) -> String {
        switch key {
        case .folder(let name), .project(let name), .area(let name): name
        case .unassigned: ""
        }
    }

    // MARK: Paths

    /// The first folder below `folder` that holds the note (so a note directly in `folder` has none).
    private static func subfolder(of folder: String?, in noteParts: [String]) -> String? {
        guard let folder else { return nil }
        let base = components(folder)
        guard !base.isEmpty, noteParts.count >= base.count + 2,
            zip(base, noteParts).allSatisfy({ $0 == $1 })
        else { return nil }
        return noteParts[base.count]
    }

    private static func components(_ path: String) -> [String] {
        // Split by scalar: a `/` followed by a combining mark is one `Character` but still a separator on disk.
        normalized(path).unicodeScalars.split(separator: "/").map { String(String.UnicodeScalarView($0)) }
    }

    private static func normalized(_ text: String) -> String { text.precomposedStringWithCanonicalMapping }

    private static func folded(_ text: String) -> String {
        normalized(text).lowercased().folding(options: .caseInsensitive, locale: nil)
    }

    /// The value of `task_area` without surrounding white space; nil when empty or nil.
    private static func cleaned(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return normalized(trimmed)
    }
}
