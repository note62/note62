import Foundation
import GRDB
import Testing
import VaultKit

@testable import IndexKit
@testable import TasksKit

/// The numbers of the sidebar are counted in SQL. They may never differ from what `TaskQuery.evaluate` gives for
/// the views, which is what the sidebar showed before the counting moved into the index.
struct TaskCountsTests {
    private static let lockedSuffix = ".md.n62lock"

    /// What the sidebar counted before: every view evaluated by `TasksKit` over the tasks of whole notes.
    private struct Truth {
        var counts = IndexedTaskCounts()
        var tags: [String: Int] = [:]
    }

    private static func truth(_ entries: [TaskEntry], context: TaskViewContext, lockedPaths: Set<String>) -> Truth {
        var result = Truth()
        let today = TaskQuery(view: .today).evaluate(entries, context: context)
        let due = today.filter { $0.kind == .today }.flatMap(\.entries)
        result.counts.today = due.count
        func count(_ view: TaskView) -> Int {
            TaskQuery(view: view).evaluate(entries, context: context).flatMap(\.entries).count
        }
        result.counts.overdue = count(.overdue)
        result.counts.inProgress = count(.inProgress)
        result.counts.upcoming = count(.upcoming)
        result.counts.noDate = count(.noDate)
        result.counts.done = count(.done)
        result.counts.dueTimesToday = Set(due.compactMap { $0.task.due?.time }).sorted()
        // The tags came from the union of four views, a task once, tasks of locked notes left out.
        var later = TaskQuery(view: .upcoming)
        later.upcomingDays = 4_000_000
        let queries = [TaskQuery(view: .today), later, TaskQuery(view: .noDate), TaskQuery(view: .inProgress)]
        var seen: Set<String> = []
        var union = 0
        var prioritized = 0
        for query in queries {
            for entry in query.evaluate(entries, context: context).flatMap(\.entries) {
                guard seen.insert("\(entry.notePath):\(entry.task.lineNumber)").inserted else { continue }
                union += 1
                if entry.task.priority != nil { prioritized += 1 }
                guard !lockedPaths.contains(entry.notePath) else { continue }
                for tag in Set(entry.task.tags.map(TagKey.of)) { result.tags[tag, default: 0] += 1 }
            }
        }
        // The view by area is that union.
        result.counts.byArea = union
        // The view by priority: the open ones of it that have a priority.
        result.counts.byPriority = prioritized
        return result
    }

    private static let tags = [
        "#kolo", "#Kolo", "#oblast/dilna", "#oblast", "#žluťoučký", "#Žluťoučký", "#zlu\u{30C}tou\u{30C}cky\u{301}",
        "#a #a", "#a/b/c", "#e\u{301}cole", "#école", "#日本", "#a-b_c",
    ]

    private static func line(_ random: inout SeededGenerator) -> String {
        func day() -> String { String(format: "2026-12-%02d", Int.random(in: 6...14, using: &random)) }
        func time() -> String {
            let times = ["00:00", "00:01", "09:30", "09:59", "10:00", "12:00", "23:58", "23:59"]
            return times.randomElement(using: &random)!
        }
        let marker = ["[ ]", "[ ]", "[@]", "[x]", "[-]", "[X]"].randomElement(using: &random)!
        var text = "- \(marker) Úkol \(Int.random(in: 0..<1000, using: &random))"
        switch Int.random(in: 0..<5, using: &random) {
        case 0: break
        case 1, 2: text += " @\(day())"
        default: text += " @\(day()) \(time())"
        }
        if Bool.random(using: &random) { text += " " + tags.randomElement(using: &random)! }
        if Int.random(in: 0..<4, using: &random) == 0 { text += " " + tags.randomElement(using: &random)! }
        if Int.random(in: 0..<6, using: &random) == 0 { text += " every week" }
        if Int.random(in: 0..<6, using: &random) == 0 { text += " !!" }
        if marker == "[x]" || marker == "[-]" { text += " done:\(day())" }
        switch Int.random(in: 0..<14, using: &random) {
        case 0: return "> " + text
        case 1: return "  " + text
        case 2: return text + " %% skryto @2026-12-01 #skryto\n%%"
        case 3: return "- [ ] Rodič @\(day())\n  " + text.dropFirst(0)
        case 4: return text + " ^blok\(Int.random(in: 0..<9999, using: &random))"
        default: return text
        }
    }

    private static func contexts() throws -> [TaskViewContext] {
        // 2026-12-10 00:00 UTC, 10:19 UTC and 2026-12-11 00:00 UTC, in zones where it is another day or another time.
        let instants = [1_796_860_800.0, 1_796_897_940.0, 1_796_947_200.0].map(Date.init(timeIntervalSince1970:))
        let zones = ["UTC", "Pacific/Auckland", "America/Los_Angeles", "Pacific/Kiritimati", "Europe/Prague"]
        var contexts: [TaskViewContext] = []
        for instant in instants {
            for name in zones {
                let zone = try #require(TimeZone(identifier: name))
                contexts.append(try #require(TaskViewContext(now: instant, timeZone: zone)))
            }
        }
        // A context that only knows the day, and days at the edge of the generated dates.
        for number in [1, 5, 6, 10, 14, 15, 28] {
            contexts.append(TaskViewContext(today: try #require(TaskDate(year: 2026, month: 12, day: number))))
        }
        for (hour, minute) in [(0, 0), (9, 30), (10, 0), (23, 59)] {
            let day = try #require(TaskDate(year: 2026, month: 12, day: 10))
            contexts.append(TaskViewContext(today: day, time: TaskTime(hour: hour, minute: minute)))
        }
        return contexts
    }

    @Test(arguments: [21, 22, 23] as [UInt64])
    func theCountsOfTheIndexAreThoseOfTheViews(seed: UInt64) async throws {
        var random = SeededGenerator(state: seed)
        let env = try TestVault()
        for number in 0..<24 {
            var text = ""
            for _ in 0..<Int.random(in: 1...8, using: &random) { text += Self.line(&random) + "\n" }
            try env.write((number % 3 == 0 ? "Čé/" : "") + "n\(number).md", text)
        }
        try env.write("Secret.md", "- [ ] Tajný @2026-12-10 #tajne\n- [@] Tajný dál #kolo\n")
        try env.write("Empty.md", "Žádné úkoly.\n")
        let index = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: index).sync()
        // A note that is locked keeps no readable text in the index; here its tasks are kept in the index only to
        // see that the names of locked notes are left out of the tags.
        let lockedPath = "Secret" + Self.lockedSuffix
        try await index.write { db in
            try db.execute(sql: "UPDATE notes SET path = ? WHERE path = 'Secret.md'", arguments: [lockedPath])
        }

        var entries: [TaskEntry] = []
        for note in try await index.notes() where note.path != lockedPath {
            let text = try env.vault.readNote(at: note.path)
            entries += TaskItem.parseAll(in: text).map { TaskEntry(notePath: note.path, task: $0) }
        }
        entries += TaskItem.parseAll(in: "- [ ] Tajný @2026-12-10 #tajne\n- [@] Tajný dál #kolo\n").map {
            TaskEntry(notePath: lockedPath, task: $0)
        }
        #expect(entries.count > 40)

        var sawValues = Set<Int>()
        var datedContexts = 0
        var withDatedCounts = 0
        for context in try Self.contexts() {
            let expected = Self.truth(entries, context: context, lockedPaths: [lockedPath])
            let counts = try await index.taskCounts(context: context)
            #expect(counts == expected.counts, "seed \(seed), \(context)")
            sawValues.formUnion([counts.today, counts.overdue, counts.inProgress, counts.upcoming])
            if context.time != nil, (7...12).contains(context.today.day), context.today.month == 12 {
                datedContexts += 1
                if counts.today + counts.overdue + counts.upcoming > 0 { withDatedCounts += 1 }
            }

            let tags = try await index.taskTagCounts(excludingPathSuffix: Self.lockedSuffix)
            let byName = Dictionary(tags.map { (TagKey.of($0.name), $0.count) }, uniquingKeysWith: +)
            #expect(byName.count == tags.count, "a tag listed twice, seed \(seed)")
            #expect(byName == expected.tags, "seed \(seed), \(context)")
            #expect(expected.tags.count > 5)
        }
        // The generated vault has something in every number, so the comparison is not between empty results.
        #expect(sawValues.count > 8)
        // The contexts made from instants and zones fall on the days of the generated notes (the dates were once
        // out of reach of every zone and nothing was compared).
        #expect(datedContexts >= 10)
        #expect(withDatedCounts == datedContexts)
        let withLocked = try await index.taskTagCounts()
        #expect(withLocked.contains { $0.name == "tajne" })
        let withoutLocked = try await index.taskTagCounts(excludingPathSuffix: Self.lockedSuffix)
        #expect(!withoutLocked.contains { $0.name == "tajne" })
    }

    @Test func theCountsAreThoseOfTheViewsOfTheIndex() async throws {
        let env = try TestVault()
        try env.write(
            "A.md",
            """
            - [ ] bez data !!!
            - [ ] dnes @2026-12-10
            - [ ] dnes pozdě @2026-12-10 23:59
            - [ ] dnes po čase @2026-12-10 08:00
            - [@] rozdělaný včera @2026-12-09 !!
            - [@] rozdělaný bez data
            - [x] hotový @2026-12-10 !!! done:2026-12-10
            - [x] hotový dřív done:2026-12-04
            - [x] hotový před týdnem done:2026-12-03
            - [x] hotový bez data
            - [-] zrušený @2026-12-10 !!
            - [~] odložený @2026-12-09 !!!
            - [~] odložený bez data
            - [ ] za 14 dní @2026-12-24 !
            - [ ] za 15 dní @2026-12-25
            - [ ] opakovaný @2026-12-11 every day
            """)
        let index = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: index).sync()
        let day = try #require(TaskDate(year: 2026, month: 12, day: 10))
        let context = TaskViewContext(today: day, time: TaskTime(hour: 9, minute: 0))
        let counts = try await index.taskCounts(context: context)
        #expect(counts.today == 2)
        #expect(counts.overdue == 2)
        #expect(counts.inProgress == 2)
        #expect(counts.upcoming == 2)
        #expect(counts.noDate == 1)
        // Postponed tasks are in no other number, whatever their date or priority.
        #expect(counts.postponed == 2)
        #expect(counts.done == 2)
        #expect(counts.byArea == 9)
        // Open and in-progress tasks with a priority only: not the done and cancelled ones, not the ones without.
        #expect(counts.byPriority == 3)
        // Only the open `!!!` one: the done `!!!` task and the lower priorities are not counted.
        #expect(counts.highPriority == 1)
        let lateTime = try #require(TaskTime(hour: 23, minute: 59))
        #expect(counts.dueTimesToday == [lateTime])
        for (view, number) in [
            (TaskView.today, counts.today + counts.overdue), (.overdue, counts.overdue),
            (.inProgress, counts.inProgress), (.upcoming, counts.upcoming), (.noDate, counts.noDate),
            (.done, counts.done), (.postponed, counts.postponed),
        ] {
            let tasks = try await index.tasks(TaskQuery(view: view), context: context).flatMap(\.tasks)
            #expect(tasks.count == number, "\(view)")
        }
        // The look back of the done view: 30 days, one day, and none.
        for days in [30, 1, 0] {
            var query = TaskQuery(view: .done)
            query.doneDays = days
            let tasks = try await index.tasks(query, context: context).flatMap(\.tasks)
            let found = try await index.taskCounts(context: context, doneDays: days)
            #expect(found.done == tasks.count, "\(days) days")
        }
    }

    @Test func tagsOfTasksInAnyCaseAreOneTagAndItsCountIsWhatTheViewShows() async throws {
        let env = try TestVault()
        try env.write("A.md", "- [ ] a #Home\n- [ ] b #home #HOME\n- [@] c #home/kitchen\n- [ ] d #Čaj\n")
        try env.write("B.md", "- [ ] e #home\n- [x] f #home\n- [ ] g #čaj\n- [ ] h #cafe\u{0301}\n")
        let index = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: index).sync()
        let counts = try await index.taskTagCounts()
        let byKey = Dictionary(counts.map { (TagKey.of($0.name), $0.count) }, uniquingKeysWith: +)
        #expect(byKey.count == counts.count, "a tag listed twice")
        #expect(byKey == ["home": 3, "home/kitchen": 1, "čaj": 2, "café": 1])
        // The count is the number of tasks of the view of the same tag.
        var entries: [TaskEntry] = []
        for note in try await index.notes() {
            let text = try env.vault.readNote(at: note.path)
            entries += TaskItem.parseAll(in: text).map { TaskEntry(notePath: note.path, task: $0) }
        }
        let context = TaskViewContext(today: try #require(TaskDate(year: 2026, month: 12, day: 10)))
        for tag in counts {
            let shown = TaskQuery(view: .tag, tag: tag.name).evaluate(entries, context: context).flatMap(\.entries)
            #expect(shown.count == tag.count, "\(tag.name)")
        }
    }

    @Test func aWindowOfNoDaysCountsNothingAndALongOneEverythingAfterToday() async throws {
        let env = try TestVault()
        try env.write("A.md", "- [ ] a @2026-12-11\n- [ ] b @2030-01-01\n- [ ] c @9999-12-31\n")
        let index = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: index).sync()
        let context = TaskViewContext(today: try #require(TaskDate(year: 2026, month: 12, day: 10)))
        let none = try await index.taskCounts(context: context, upcomingDays: 0)
        #expect(none.upcoming == 0)
        let long = try await index.taskCounts(context: context, upcomingDays: 4_000_000)
        #expect(long.upcoming == 3)
        let last = TaskViewContext(today: try #require(TaskDate(year: 9999, month: 12, day: 31)))
        let atTheEnd = try await index.taskCounts(context: last)
        #expect(atTheEnd.today == 1 && atTheEnd.upcoming == 0)
    }
}
