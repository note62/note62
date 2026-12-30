import Foundation
import GRDB
import VaultKit

extension VaultIndex {
    /// The one place that says which notes the task overviews leave out (docs/07, "Archiv a koš"): the sidebar
    /// counts, the views, the kanban and calendar, the tags of tasks, the notifications, the `tasks` blocks and the
    /// tools of the agent and of MCP all read tasks through the queries that put these conditions into their SQL.
    /// A new reason to leave a note out is one more condition here.
    ///
    /// - The trash (`.trash/`) is never part of the index (the scan ignores it); the condition keeps rows that an
    ///   older build might have left there out as well.
    /// - The folder with the role Archive, with the folders below it, unless `folder` (the folder a view or a block
    ///   asks for) is that folder or lies in it: a view that names the archive gets what is in it.
    /// - A note with `task_scope: local` in its frontmatter (docs/07): its checklist is for the note only. The flag
    ///   is stored with the note, so a change of the property shows after the note is indexed again.
    /// - The folders with the role "Tasks only in notes", with the folders below them: the same as the property in
    ///   every note there. Unlike the archive there is no exception for a view that names the folder.
    /// - The folder of the templates, with the folders below it: a checkbox in a template is text for the notes made
    ///   from it. Like the role "Tasks only in notes" there is no exception for a view that names the folder.
    /// - The journals (ADR 0015), with the folders below them and with no exception either.
    ///
    /// Tasks of one note (``tasks(inNote:)``) and one task by its identity (``task(id:)``) are not an overview and
    /// are not filtered.
    ///
    /// - Parameters:
    ///   - folder: the folder of the query, if it has one.
    ///   - notes: the alias of the `notes` table in the query.
    /// - Returns: conditions to join with `AND`; never empty.
    func overviewConditions(folder: String? = nil, notes alias: String = "n") -> ([String], StatementArguments) {
        let column = "\(alias).path_key"
        var conditions: [String] = []
        var arguments = StatementArguments()
        func leaveOut(_ path: String) {
            let (condition, found) = Region(path: path, subtree: true).sqlCondition(column: column)
            conditions.append("NOT \(condition)")
            arguments += found
        }
        conditions.append("\(alias).local_tasks = 0")
        leaveOut(Vault.trashFolderName)
        if let archive = Self.usableFolder(archiveFolder) {
            let wanted = Self.normalizedFolder(folder)
            if wanted.map({ !VaultPath.isDescendant($0, of: archive) }) ?? true { leaveOut(archive) }
        }
        for local in localTaskFolders.compactMap(Self.usableFolder) { leaveOut(local) }
        if let templates = Self.usableFolder(templatesFolder?.path) { leaveOut(templates) }
        for journal in journalFolders.compactMap(Self.usableFolder) { leaveOut(journal) }
        return (conditions, arguments)
    }

    /// The notes whose tasks an overview of `folder` (nil: of the whole vault) shows, for the views that read the
    /// tasks note by note: the saved boards and calendars of ViewsKit.
    public func overviewNoteIDs(folder: String? = nil) async throws -> Set<UUID> {
        let (conditions, arguments) = overviewConditions(folder: folder)
        return try await read { db in
            let uids = try String.fetchAll(
                db, sql: "SELECT n.uid FROM notes n WHERE \(conditions.joined(separator: " AND "))",
                arguments: arguments)
            return Set(uids.compactMap { UUID(uuidString: $0) })
        }
    }

    /// Whether the tasks of the note at a path stay out of the table counts of ViewsKit, which are read note by note:
    /// it lies in the folder of the templates or in a journal. The folders are read once, when the filter is made.
    public func tasksLeftOutFilter() -> @Sendable (String) -> Bool {
        // The root is no folder of templates here: it would leave out everything.
        let templates = templatesFolder.flatMap { Self.usableFolder($0.path) == nil ? nil : $0 }
        let journals = journalFolders.compactMap(Self.usableFolder)
        return { path in
            templates?.contains(path) == true || journals.contains { VaultPath.isDescendant(path, of: $0) }
        }
    }

    /// Whether the note at a path is a template that a view of `folder` (nil: of the whole vault) leaves out: a view of
    /// the folder of the templates, or of a folder in it, shows them. The folder is read once.
    public func templatesLeftOutFilter(folder: String?) -> @Sendable (String) -> Bool {
        guard let templates = templatesFolder, Self.usableFolder(templates.path) != nil,
            !(Self.normalizedFolder(folder).map(templates.contains) ?? false)
        else { return { _ in false } }
        return { templates.contains($0) }
    }

    /// A folder as a path of the vault; `nil` for none or for the root (which would leave out everything).
    private static func usableFolder(_ path: String?) -> String? {
        guard let path else { return nil }
        let folder = VaultPath.components(path).joined(separator: "/")
        return folder.isEmpty ? nil : folder
    }
}
