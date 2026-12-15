import ArgumentParser
import Foundation
import IndexKit
import TasksKit

// MARK: index

struct IndexCommand: ParsableCommand, CLIExecutable {
    static let configuration = CommandConfiguration(
        commandName: "index",
        abstract: "Build or update the index of a vault and print statistics and problems.")

    @OptionGroup var options: VaultOptions

    @Flag(name: .long, help: "Read and hash every note, also those whose size and modification time did not change.")
    var deep = false

    @Flag(name: .long, help: "Delete everything in the index first and index the vault from scratch.")
    var rebuild = false

    @Flag(
        name: .long,
        help: "Do not change the index: compare its notes with a fresh walk of the vault and list the differences.")
    var check = false

    func validate() throws {
        if check && (deep || rebuild) { throw ValidationError("--check cannot be combined with --deep or --rebuild.") }
    }

    private func executeCheck(_ environment: CLIEnvironment) async throws {
        let vault = try options.openVault()
        let index = try VaultIndex.open(vault: vault, directory: options.indexDirectoryURL, mode: .readOnly)
        let comparison = try await index.compareNotes(with: vault)
        if options.json {
            environment.print(
                try JSONOutput.render(
                    IndexCheckJSON(vault: VaultInfoJSON(vault), indexPath: index.databaseURL.path, comparison)))
            return
        }
        environment.print("Vault: \(vault.name.terminalSafe) (\(vault.rootURL.path.terminalSafe))")
        environment.print("Index: \(index.databaseURL.path)")
        environment.print(
            "Notes in the index \(comparison.indexNotes) (\(comparison.indexNotesInHiddenFolders) in hidden folders), "
                + "notes on the disk \(comparison.diskNotes)")
        for (title, entries) in [
            ("Only in the index", comparison.indexOnly), ("Only on the disk", comparison.diskOnly),
        ] {
            guard !entries.isEmpty else { continue }
            environment.print("\(title) (\(entries.count)):")
            for entry in entries {
                let other = entry.reason.relatedPath.map { " (\($0.terminalSafe))" } ?? ""
                environment.print("  \(entry.path.terminalSafe): \(entry.reason.code)\(other)")
            }
        }
        if comparison.isConsistent { environment.print("The index has the same notes as the disk.") }
    }

    func execute(_ environment: CLIEnvironment) async throws {
        if check { return try await executeCheck(environment) }
        let vault = try options.openVault()
        let index = try VaultIndex.open(vault: vault, directory: options.indexDirectoryURL)
        if rebuild { try await index.erase() }
        let report = try await VaultIndexer(vault: vault, index: index).sync(deep: deep)
        let stats = try await index.stats()
        let issues = try await index.issues()

        if options.json {
            environment.print(
                try JSONOutput.render(
                    IndexResultJSON(
                        vault: VaultInfoJSON(vault), indexPath: index.databaseURL.path, rebuilt: index.wasRebuilt,
                        rebuildReason: index.rebuildReason, report: ReportJSON(report), stats: StatsJSON(stats),
                        issues: issues.map(IssueJSON.init))))
            return
        }
        environment.print("Vault: \(vault.name.terminalSafe) (\(vault.rootURL.path.terminalSafe))")
        environment.print("Index: \(index.databaseURL.path)")
        if let reason = index.rebuildReason {
            environment.print("The index could not be used and was created again: \(reason.terminalSafe)")
        }
        environment.print(
            String(
                format: "Indexed in %.2f s: %d added, %d updated, %d moved, %d removed", report.duration,
                report.added, report.updated, report.moved, report.removed))
        environment.print(
            "Notes \(stats.notes), attachments \(stats.attachments), links \(stats.links) "
                + "(\(stats.unresolvedLinks) unresolved), tags \(stats.tags), tasks \(stats.tasks), "
                + "problems \(stats.issues)")
        for issue in issues {
            environment.print("  \(issue.kind.rawValue): \(issue.path.terminalSafe): \(issue.message.terminalSafe)")
        }
    }
}

// MARK: search

struct SearchCommand: ParsableCommand, CLIExecutable {
    static let configuration = CommandConfiguration(
        commandName: "search",
        abstract: "Full text search in titles and bodies.",
        discussion: "Case and diacritics do not matter. All words must be in the note, \"quoted words\" are a phrase.")

    @OptionGroup var options: VaultOptions
    @OptionGroup var sync: SyncOptions

    @Argument(help: "What to search for.")
    var query: String

    @Option(name: .long, help: "Maximum number of results.")
    var limit = 20

    @Option(name: .long, help: "Only notes in this folder (vault-relative path) and below.")
    var folder: String?

    @Flag(name: .customLong("whole-words"), help: "The last word must be complete (no search as you type).")
    var wholeWords = false

    func validate() throws {
        guard limit > 0 else { throw ValidationError("--limit must be a positive number.") }
    }

    func execute(_ environment: CLIEnvironment) async throws {
        let index = try await openIndex(options, sync: !sync.noSync)
        let hits = try await index.search(query, limit: limit, folder: folder, prefixLast: !wholeWords)
        if options.json {
            environment.print(try JSONOutput.render(SearchResultJSON(query: query, hits: hits.map(SearchHitJSON.init))))
            return
        }
        for hit in hits {
            environment.print("\(hit.note.path.terminalSafe)  \(hit.note.title.terminalSafe)")
            let snippet = hit.snippet.text.terminalSafe
            if !snippet.isEmpty { environment.print("    \(snippet)") }
        }
        if hits.isEmpty { environment.warn("No results.") }
    }
}

// MARK: tasks

/// The views of `TasksKit` as command line values. `TaskView` has the same raw values (docs/07).
enum TaskViewName: String, CaseIterable, ExpressibleByArgument {
    case today, overdue, upcoming
    case inProgress = "in-progress"
    case postponed
    case noDate = "no-date"
    case tag, done

    var view: TaskView {
        // Every case here has a view of the same name; a test checks that no view is missing.
        TaskView(rawValue: rawValue) ?? .today
    }
}

enum PriorityName: String, CaseIterable, ExpressibleByArgument {
    case low, medium, high

    var priority: TaskPriority {
        switch self {
        case .low: .low
        case .medium: .medium
        case .high: .high
        }
    }
}

enum ExtraState: String, CaseIterable, ExpressibleByArgument {
    case done, cancelled

    var state: TaskState { self == .done ? .done : .cancelled }
}

struct TasksCommand: ParsableCommand, CLIExecutable {
    static let configuration = CommandConfiguration(
        commandName: "tasks",
        abstract: "Views on the tasks of a vault (docs/07).",
        discussion: """
            Views: \(TaskViewName.allCases.map(\.rawValue).joined(separator: ", ")). The view `tag` needs --tag.
            "Today" is the calendar day of the current time in the time zone of the machine; --today and
            --time-zone change that. Due dates are wall-clock values and are not converted.
            """)

    @OptionGroup var options: VaultOptions
    @OptionGroup var sync: SyncOptions

    @Argument(help: "The view: \(TaskViewName.allCases.map(\.rawValue).joined(separator: " | ")).")
    var view: TaskViewName

    @Option(name: .long, help: "The day to compute the view for, YYYY-MM-DD (default: today in --time-zone).")
    var today: String?

    @Option(name: .customLong("time-zone"), help: "Time zone that decides what today is, e.g. Europe/Prague.")
    var timeZone: String?

    @Option(name: .long, help: "Only tasks in notes in this folder (vault-relative path) and below.")
    var folder: String?

    @Option(name: .long, help: "Only tasks with this tag (without #). Required by the view `tag`.")
    var tag: String?

    @Option(name: .long, help: "Only tasks with exactly this priority: low (!), medium (!!), high (!!!).")
    var priority: PriorityName?

    @Option(name: .long, help: "Show also tasks in this state: done, cancelled. Can be repeated.")
    var include: [ExtraState] = []

    @Option(name: .long, help: "At most this many tasks.")
    var limit: Int?

    @Option(name: .customLong("upcoming-days"), help: "How many days ahead the view `upcoming` looks.")
    var upcomingDays = 14

    @Option(name: .customLong("done-days"), help: "How many days back the view `done` looks, today included.")
    var doneDays = 7

    func validate() throws {
        if view == .tag, (tag ?? "").isEmpty {
            throw ValidationError("The view `tag` needs --tag <name>.")
        }
        if let limit, limit < 1 { throw ValidationError("--limit must be a positive number.") }
        guard upcomingDays >= 1, doneDays >= 1 else {
            throw ValidationError("--upcoming-days and --done-days must be positive numbers.")
        }
        if let today, TaskDate(today) == nil {
            throw ValidationError("--today must be a real date in the form YYYY-MM-DD.")
        }
        if let timeZone, TimeZone(identifier: timeZone) == nil {
            throw ValidationError("Unknown time zone '\(timeZone)'.")
        }
        if today != nil, timeZone != nil {
            throw ValidationError("Use either --today or --time-zone, not both.")
        }
    }

    private func context(_ environment: CLIEnvironment) throws -> TaskViewContext {
        if let today, let date = TaskDate(today) { return TaskViewContext(today: date) }
        let zone = timeZone.flatMap { TimeZone(identifier: $0) } ?? environment.timeZone
        guard let context = TaskViewContext(now: environment.now(), timeZone: zone) else {
            throw CLIError.failure("the current date is outside the supported years")
        }
        return context
    }

    func execute(_ environment: CLIEnvironment) async throws {
        let context = try context(environment)
        let index = try await openIndex(options, sync: !sync.noSync)
        var query = TaskQuery(
            view: view.view, folder: folder, tag: tag, priority: priority?.priority,
            include: Set(include.map(\.state)), limit: limit)
        query.upcomingDays = upcomingDays
        query.doneDays = doneDays
        let groups = try await index.tasks(query, context: context)

        if options.json {
            environment.print(
                try JSONOutput.render(
                    TasksResultJSON(
                        view: view.rawValue, today: context.today.description, groups: groups.map(TaskGroupJSON.init))))
            return
        }
        for group in groups {
            environment.print(Self.title(of: group.kind, view: view, today: context.today) + " (\(group.tasks.count))")
            for task in group.tasks { environment.print("  " + Self.line(for: task)) }
        }
        if groups.isEmpty { environment.warn("No tasks.") }
    }

    static func title(of kind: TaskGroupKind, view: TaskViewName, today: TaskDate) -> String {
        switch kind {
        case .overdue: "Overdue"
        case .today: "Today (\(today))"
        case .day(let day): "\(day) \(day.weekday.rawValue)"
        case .all: view.rawValue
        case .priority(let level): "Priority \(level.token)"
        }
    }

    static func line(for indexed: IndexedTask) -> String {
        let task = indexed.task
        var parts = ["[\(task.state.marker)]"]
        if let priority = task.priority { parts.append(priority.token) }
        parts.append(task.text.terminalSafe)
        if let due = task.due { parts.append(due.description) }
        if let recurrence = task.recurrence { parts.append(TaskJSON.recurrenceText(recurrence)) }
        if let done = task.completedOn { parts.append("done:\(done)") }
        parts.append(contentsOf: task.tags.map { "#" + $0.terminalSafe })
        parts.append("(\(indexed.notePath.terminalSafe):\(indexed.line + 1))")
        return parts.joined(separator: " ")
    }
}

// MARK: links

struct LinksCommand: ParsableCommand, CLIExecutable {
    static let configuration = CommandConfiguration(
        commandName: "links",
        abstract: "Check the links of a vault.",
        discussion: "So far the only mode is --broken: links that point nowhere or have several equally near targets.")

    @OptionGroup var options: VaultOptions
    @OptionGroup var sync: SyncOptions

    @Flag(name: .long, help: "List unresolved and ambiguous links.")
    var broken = false

    func validate() throws {
        guard broken else { throw ValidationError("Use --broken; it is the only mode so far.") }
    }

    func execute(_ environment: CLIEnvironment) async throws {
        let index = try await openIndex(options, sync: !sync.noSync)
        let found = try await index.unresolvedLinks(includeAmbiguous: true)
        let links = found.map { backlink in
            BrokenLinkJSON(
                path: backlink.source.path, line: backlink.link.line + 1, kind: backlink.link.kind.rawValue,
                target: backlink.link.target, heading: backlink.link.heading, blockID: backlink.link.blockID,
                status: backlink.link.resolution == .ambiguous ? "ambiguous" : "unresolved")
        }
        if options.json {
            environment.print(try JSONOutput.render(LinksResultJSON(links: links)))
            return
        }
        for link in links {
            environment.print(
                "\(link.path.terminalSafe):\(link.line): \(link.status) \(link.kind) \(link.target.terminalSafe)")
        }
        if links.isEmpty { environment.warn("No broken links.") }
    }
}
