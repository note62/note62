import Foundation
import Testing

@testable import TasksKit

private func date(_ s: String) -> TaskDate { TaskDate(s)! }

private let context = TaskViewContext(today: date("2026-12-10"))

/// Entries of one note; `lineNumber` comes from the position in the note.
private func entries(_ path: String, _ note: String) -> [TaskEntry] {
    TaskItem.parseAll(in: note).map { TaskEntry(notePath: path, task: $0) }
}

private func texts(_ groups: [TaskGroup]) -> [String] {
    groups.flatMap(\.entries).map(\.task.text)
}

private let sample: [TaskEntry] =
    entries(
        "Projects/a.md",
        """
        - [ ] overdue old @2026-12-01
        - [ ] overdue new @2026-12-09 !!!
        - [@] today wip @2026-12-10 09:00
        - [ ] today no time @2026-12-10
        - [ ] today late @2026-12-10 18:00 !
        - [ ] tomorrow @2026-12-11 #kolo
        - [ ] in 14 days @2026-12-24
        - [ ] in 15 days @2026-12-25
        - [ ] nodate
        - [@] wip nodate #kolo
        - [x] done today @2026-12-01 done:2026-12-10 #kolo
        - [x] done 7 days ago done:2026-12-04
        - [x] done 6 days ago done:2026-12-05
        - [x] done without date
        - [-] cancelled @2026-12-05
        - [~] postponed overdue @2026-12-01
        - [~] postponed today @2026-12-10
        - [~] postponed nodate

        """)
    + entries("Inbox.md", "- [ ] inbox overdue @2026-12-09 !!\n- [ ] inbox today @2026-12-10\n")

@Test func todayGroupsOverdueAndToday() {
    let groups = TaskQuery(view: .today).evaluate(sample, context: context)
    #expect(groups.map(\.kind) == [.overdue, .today])
    // due date, then priority (high first), then note path, then line
    #expect(groups[0].entries.map(\.task.text) == ["overdue old", "overdue new", "inbox overdue"])
    #expect(groups[1].entries.map(\.task.text) == ["inbox today", "today no time", "today wip", "today late"])
}

@Test func overdueView() {
    let groups = TaskQuery(view: .overdue).evaluate(sample, context: context)
    #expect(groups.map(\.kind) == [.all])
    #expect(texts(groups) == ["overdue old", "overdue new", "inbox overdue"])
}

@Test func upcomingView() {
    let groups = TaskQuery(view: .upcoming).evaluate(sample, context: context)
    #expect(groups.map(\.kind) == [.day(date("2026-12-11")), .day(date("2026-12-24"))])
    #expect(texts(groups) == ["tomorrow", "in 14 days"])
    var short = TaskQuery(view: .upcoming)
    short.upcomingDays = 1
    #expect(texts(short.evaluate(sample, context: context)) == ["tomorrow"])
    short.upcomingDays = 0
    #expect(short.evaluate(sample, context: context).isEmpty)
}

@Test func inProgressNoDateAndTagViews() {
    #expect(texts(TaskQuery(view: .inProgress).evaluate(sample, context: context)) == ["today wip", "wip nodate"])
    #expect(texts(TaskQuery(view: .noDate).evaluate(sample, context: context)) == ["nodate"])
    #expect(texts(TaskQuery(view: .tag, tag: "kolo").evaluate(sample, context: context)) == ["tomorrow", "wip nodate"])
    #expect(
        texts(TaskQuery(view: .tag, tag: "#kolo", include: [.done]).evaluate(sample, context: context))
            == ["done today", "tomorrow", "wip nodate"])
    #expect(TaskQuery(view: .tag).evaluate(sample, context: context).isEmpty)
    #expect(TaskQuery(view: .tag, tag: "nope").evaluate(sample, context: context).isEmpty)
}

@Test func doneViewWindowIsCalendarDaysIncludingToday() {
    // 7 days: 4 December .. 10 December, so done:2026-12-04 is the oldest one inside
    var query = TaskQuery(view: .done)
    #expect(texts(query.evaluate(sample, context: context)) == ["done today", "done 6 days ago", "done 7 days ago"])
    query.doneDays = 6
    #expect(texts(query.evaluate(sample, context: context)) == ["done today", "done 6 days ago"])
    query.doneDays = 1
    #expect(texts(query.evaluate(sample, context: context)) == ["done today"])
    query.doneDays = 0
    #expect(query.evaluate(sample, context: context).isEmpty)
    query.doneDays = Int.max
    #expect(texts(query.evaluate(sample, context: context)).count == 3)  // the window reaches before year 1
    query.doneDays = Int.min
    #expect(query.evaluate(sample, context: context).isEmpty)
}

@Test func doneTasksFromAnotherTimeZoneStayVisible() {
    // done: 2026-12-11 was written where it was already the 11th; here it is the 10th: still shown, newest first
    let future = entries("n.md", "- [x] same done:2026-12-10\n- [x] ahead done:2026-12-11\n")
    #expect(texts(TaskQuery(view: .done).evaluate(future, context: context)) == ["ahead", "same"])
}

@Test func postponedTasksAreInNoActiveView() {
    let postponed = ["postponed overdue", "postponed today", "postponed nodate"]
    for view in [TaskView.today, .overdue, .upcoming, .inProgress, .noDate, .done] {
        let found = texts(TaskQuery(view: view).evaluate(sample, context: context))
        #expect(Set(found).isDisjoint(with: postponed), "\(view)")
    }
    // the view of postponed tasks holds them whatever their date, in the order of the other views
    let groups = TaskQuery(view: .postponed).evaluate(sample, context: context)
    #expect(groups.map(\.kind) == [.all])
    #expect(texts(groups) == postponed)
    // the due date of a postponed task is not touched, so it counts again once it is open
    let reopened = entries("n.md", "- [ ] back @2026-12-01\n")
    #expect(texts(TaskQuery(view: .overdue).evaluate(reopened, context: context)) == ["back"])
    #expect(TaskView(rawValue: "postponed") == .postponed)
}

@Test func includeWidensTheStatesNotTheConditions() {
    let withDone = TaskQuery(view: .today, include: [.done]).evaluate(sample, context: context)
    #expect(texts(withDone).contains("done today"))  // due 2026-12-01 <= today
    #expect(!texts(withDone).contains("done 6 days ago"))  // no due date
    let withCancelled = TaskQuery(view: .overdue, include: [.cancelled]).evaluate(sample, context: context)
    #expect(texts(withCancelled).contains("cancelled"))
    #expect(!texts(TaskQuery(view: .overdue).evaluate(sample, context: context)).contains("cancelled"))
    // only done and cancelled are widened
    #expect(texts(TaskQuery(view: .inProgress, include: [.open]).evaluate(sample, context: context)).count == 2)
}

@Test func filters() {
    #expect(
        texts(TaskQuery(view: .today, folder: "Projects").evaluate(sample, context: context))
            == ["overdue old", "overdue new", "today no time", "today wip", "today late"])
    #expect(texts(TaskQuery(view: .overdue, folder: "Inbox.md").evaluate(sample, context: context)).isEmpty)
    #expect(texts(TaskQuery(view: .overdue, folder: "Proj").evaluate(sample, context: context)).isEmpty)
    #expect(texts(TaskQuery(view: .overdue, folder: "/Projects/").evaluate(sample, context: context)).count == 2)
    #expect(texts(TaskQuery(view: .overdue, priority: .high).evaluate(sample, context: context)) == ["overdue new"])
    #expect(texts(TaskQuery(view: .overdue, priority: .medium).evaluate(sample, context: context)) == ["inbox overdue"])
    #expect(texts(TaskQuery(view: .overdue, folder: "/").evaluate(sample, context: context)).count == 3)
}

@Test func folderAndTagCompareInNFC() {
    let note = entries("Pr\u{0159}\u{00ED}loha/\u{00E9}.md", "- [ ] a @2026-12-01 #caf\u{00E9}\n")
    #expect(TaskQuery(view: .overdue, folder: "Pr\u{0159}\u{00ED}loha").evaluate(note, context: context).count == 1)
    #expect(
        TaskQuery(view: .overdue, folder: "Pr\u{0072}\u{030C}\u{00ED}loha").evaluate(note, context: context).count == 1)
    #expect(TaskQuery(view: .overdue, folder: "Prilohy").evaluate(note, context: context).isEmpty)
    #expect(TaskQuery(view: .overdue, tag: "cafe\u{0301}").evaluate(note, context: context).count == 1)
    #expect(TaskQuery(view: .overdue, tag: "caf\u{00E9}").evaluate(note, context: context).count == 1)
}

@Test func limitTakesTheFirstOfTheSortedList() {
    #expect(
        texts(TaskQuery(view: .today, limit: 2).evaluate(sample, context: context)) == ["overdue old", "overdue new"])
    #expect(TaskQuery(view: .today, limit: 2).evaluate(sample, context: context).map(\.kind) == [.overdue])
    #expect(TaskQuery(view: .today, limit: 0).evaluate(sample, context: context).isEmpty)
    #expect(TaskQuery(view: .today, limit: -3).evaluate(sample, context: context).isEmpty)
    #expect(texts(TaskQuery(view: .today, limit: Int.max).evaluate(sample, context: context)).count == 7)
}

@Test func emptyInput() {
    for view in TaskView.allCases {
        #expect(TaskQuery(view: view, tag: "x").evaluate([], context: context).isEmpty)
    }
}

@Test func evaluationIsIndependentOfTheInputOrder() {
    let forward = TaskQuery(view: .today).evaluate(sample, context: context)
    let backward = TaskQuery(view: .today).evaluate(sample.reversed(), context: context)
    #expect(forward == backward)
}

@Test func dueWithoutTimeSortsBeforeTheSameDayWithTime() {
    let list = entries("n.md", "- [ ] late @2026-12-09 18:00\n- [ ] early @2026-12-09 08:00\n- [ ] none @2026-12-09\n")
    #expect(texts(TaskQuery(view: .overdue).evaluate(list, context: context)) == ["none", "early", "late"])
}

@Test func changingTheTimeZoneMovesOnlyToday() throws {
    let list = entries("n.md", "- [ ] a @2026-12-11\n- [ ] b @2026-12-10\n")
    let moment = Date(timeIntervalSince1970: 1_796_945_400)  // 2026-12-10T23:30:00Z
    let utc = try #require(TaskViewContext(now: moment, timeZone: TimeZone(secondsFromGMT: 0)!))
    let east = try #require(TaskViewContext(now: moment, timeZone: TimeZone(secondsFromGMT: 2 * 3600)!))
    #expect(utc.today == date("2026-12-10"))
    #expect(east.today == date("2026-12-11"))
    #expect(texts(TaskQuery(view: .overdue).evaluate(list, context: utc)).isEmpty)
    #expect(texts(TaskQuery(view: .overdue).evaluate(list, context: east)) == ["b"])
    #expect(texts(TaskQuery(view: .upcoming).evaluate(list, context: utc)) == ["a"])
    #expect(texts(TaskQuery(view: .upcoming).evaluate(list, context: east)).isEmpty)
}

@Test func upcomingWindowAcrossMonthEndAndLeapDay() {
    let list = entries("n.md", "- [ ] a @2028-02-29\n- [ ] b @2028-03-01\n- [ ] c @2028-03-13\n- [ ] d @2028-03-14\n")
    let today = TaskViewContext(today: date("2028-02-28"))
    #expect(texts(TaskQuery(view: .upcoming).evaluate(list, context: today)) == ["a", "b", "c"])
    let yearEnd = entries("n.md", "- [ ] a @2027-01-01\n- [ ] b @2027-01-13\n- [ ] c @2027-01-14\n")
    #expect(
        texts(TaskQuery(view: .upcoming).evaluate(yearEnd, context: TaskViewContext(today: date("2026-12-31"))))
            == ["a", "b", "c"])  // the window ends on 14 January, inclusive
    let beyond = entries("n.md", "- [ ] a @2027-01-14\n- [ ] b @2027-01-15\n")
    #expect(
        texts(TaskQuery(view: .upcoming).evaluate(beyond, context: TaskViewContext(today: date("2026-12-31"))))
            == ["a"])
}

@Test func contextAtTheEdgesOfTheCalendar() {
    let list = entries("n.md", "- [ ] a @9999-12-31\n- [x] b done:0001-01-01\n")
    let last = TaskViewContext(today: date("9999-12-31"))
    #expect(texts(TaskQuery(view: .upcoming).evaluate(list, context: last)).isEmpty)
    #expect(texts(TaskQuery(view: .today).evaluate(list, context: last)) == ["a"])
    let first = TaskViewContext(today: date("0001-01-01"))
    #expect(texts(TaskQuery(view: .done).evaluate(list, context: first)) == ["b"])
    #expect(TaskViewContext(now: Date(timeIntervalSince1970: 1e14), timeZone: TimeZone(secondsFromGMT: 0)!) == nil)
}

@Test func upcomingGroupingHandlesManyTasksOnOneDay() {
    let note = String(repeating: "- [ ] a @2026-12-11\n", count: 20_000) + "- [ ] b @2026-12-12\n"
    let groups = TaskQuery(view: .upcoming).evaluate(entries("n.md", note), context: context)
    #expect(groups.map(\.entries.count) == [20_000, 1])
}

@Test func aViewByTagIgnoresTheCaseOfTheTag() {
    let note = entries(
        "n.md",
        "- [ ] one #Home\n- [ ] two #home\n- [ ] three #HOME #x\n- [ ] four #home/kitchen\n- [ ] five #Čaj\n- [ ] six #čaj\n"
    )
    #expect(
        texts(TaskQuery(view: .tag, tag: "home").evaluate(note, context: context)).sorted() == ["one", "three", "two"])
    #expect(
        texts(TaskQuery(view: .tag, tag: "#HoMe").evaluate(note, context: context)).sorted() == ["one", "three", "two"])
    // A nested tag is its own tag, not a part of its parent.
    #expect(texts(TaskQuery(view: .tag, tag: "Home/Kitchen").evaluate(note, context: context)) == ["four"])
    // Accents are kept and the case of accented letters is ignored.
    #expect(texts(TaskQuery(view: .tag, tag: "ČAJ").evaluate(note, context: context)).sorted() == ["five", "six"])
    #expect(TaskQuery(view: .tag, tag: "caj").evaluate(note, context: context).isEmpty)
}

@Test func theKeyOfATagIsInNFCWithoutCaseAndWithoutTheHash() {
    #expect(TagKey.of("#Café") == TagKey.of("cafe\u{0301}"))
    #expect(TagKey.of("A/B") == "a/b")
    #expect(TagKey.of("a/b") != TagKey.of("a"))
    #expect(TagKey.of("cafe") != TagKey.of("café"))
    #expect(TagKey.contains(["Home", "x"], "#home"))
    #expect(!TagKey.contains(["home/kitchen"], "home"))
}
