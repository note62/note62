// swiftlint:disable identifier_name
// Short names for the tested task (`t`, `u`) keep the one-line expectations readable.

import Testing

@testable import TasksKit

private func task(_ line: String) -> TaskItem {
    guard let item = TaskItem.parse(line: line) else {
        Issue.record("not a task: \(line)")
        return TaskItem.parse(line: "- [ ] x")!
    }
    return item
}

private func date(_ s: String) -> TaskDate { TaskDate(s)! }

private func due(_ s: String, _ h: Int? = nil, _ m: Int = 0) -> TaskDue {
    TaskDue(date: date(s), time: h.flatMap { TaskTime(hour: $0, minute: m) })
}

@Test func moduleName() {
    #expect(TasksKitModule.name == "TasksKit")
}

// MARK: Examples from docs/07

@Test func exampleWithDueTimeAndPriority() {
    let t = task("- [ ] Zavolat do servisu @2026-12-11 09:30 !!")
    #expect(t.state == .open)
    #expect(t.text == "Zavolat do servisu")
    #expect(t.due == due("2026-12-11", 9, 30))
    #expect(t.priority == .medium)
}

@Test func exampleInProgress() {
    let t = task("- [@] Rozpracovaný úkol @2026-12-12")
    #expect(t.state == .inProgress)
    #expect(t.due == due("2026-12-12"))
    #expect(t.due?.time == nil)
}

@Test func exampleRecurrenceAndTag() {
    let t = task("- [ ] Promazat řetěz @2026-12-13 every week #kolo")
    #expect(t.recurrence == .interval(count: 1, unit: .week))
    #expect(t.tags == ["kolo"])
    #expect(t.text == "Promazat řetěz")
}

@Test func exampleDone() {
    let t = task("- [x] Odeslat fakturu @2026-12-10 done:2026-12-10")
    #expect(t.state == .done)
    #expect(t.completedOn == date("2026-12-10"))
    #expect(t.text == "Odeslat fakturu")
}

@Test func examplePostponed() {
    let t = task("- [~] Přestavět kolo na zimu @2026-12-20 #kolo")
    #expect(t.state == .postponed)
    #expect(t.text == "Přestavět kolo na zimu")
    #expect(t.due?.date == date("2026-12-20") && t.tags == ["kolo"])
    #expect(TaskState.postponed.marker == "~")
    // the other tokens stay as they are when the state changes, in both directions
    var line = t
    line.setState(.open)
    #expect(line.source == "- [ ] Přestavět kolo na zimu @2026-12-20 #kolo")
    line.setState(.postponed)
    #expect(line.source == "- [~] Přestavět kolo na zimu @2026-12-20 #kolo")
}

@Test func exampleCancelled() {
    let t = task("- [-] Zrušený úkol")
    #expect(t.state == .cancelled)
    #expect(t.text == "Zrušený úkol")
    #expect(t.due == nil && t.priority == nil && t.recurrence == nil && t.tags.isEmpty && t.completedOn == nil)
}

@Test func statesAndBullets() {
    #expect(task("- [X] a").state == .done)
    #expect(task("* [ ] a").bullet == "*")
    #expect(task("+ [ ] a").bullet == "+")
    #expect(task("12. [ ] a").bullet == "12.")
    #expect(task("1) [ ] a").bullet == "1)")
    #expect(task("    - [ ] a").indentWidth == 4)
    #expect(task("\t- [ ] a").indentWidth == 4)
    #expect(task("> - [ ] a").prefix == "> ")
    #expect(task("> > - [ ] a").bullet == "-")
}

@Test func notTasks() {
    for line in ["- [] a", "- [y] a", "-[ ] a", "- [ ]a", "[ ] a", "text", "", "1)[ ] a", "- [ ", "- [ ]\nx", "-"] {
        #expect(TaskItem.parse(line: line) == nil, "\(line)")
    }
}

@Test func emptyText() {
    #expect(task("- [ ]").text == "")
    #expect(task("- [ ] ").text == "")
}

// MARK: Grammar edge cases

@Test func atNeedsValidDate() {
    #expect(task("- [ ] napsat @petrovi").due == nil)
    #expect(task("- [ ] napsat @petrovi").text == "napsat @petrovi")
    #expect(task("- [ ] mail a@2026-12-11 x").due == nil)
    #expect(task("- [ ] x @2026-02-30").due == nil)
    #expect(task("- [ ] x @2026-13-01").due == nil)
    #expect(task("- [ ] x @2026-00-10").due == nil)
    #expect(task("- [ ] x @2026-02-30").text == "x @2026-02-30")
    #expect(task("- [ ] x @2028-02-29").due == due("2028-02-29"))
    #expect(task("- [ ] x @2027-02-29").due == nil)
    #expect(task("- [ ] x @2100-02-29").due == nil)
    #expect(task("- [ ] x @2000-02-29").due == due("2000-02-29"))
}

@Test func timeRules() {
    #expect(task("- [ ] x @2026-12-11 9:30").due == due("2026-12-11", 9, 30))
    #expect(task("- [ ] x @2026-12-11  09:30").due == due("2026-12-11"))
    #expect(task("- [ ] x @2026-12-11  09:30").text == "x 09:30")
    #expect(task("- [ ] x @2026-12-11 25:00").due == due("2026-12-11"))
    #expect(task("- [ ] x @2026-12-11 09:60").due == due("2026-12-11"))
    #expect(task("- [ ] x @2026-12-11 09:30x").due == due("2026-12-11"))
    #expect(task("- [ ] x @2026-12-11 09:30x").text == "x 09:30x")
    #expect(task("- [ ] x @2026-12-11 23:59.").due == due("2026-12-11", 23, 59))
}

@Test func dueGluedToTextIsNotATerm() {
    #expect(task("- [ ] x @2026-12-11x").due == nil)
    #expect(task("- [ ] x @2026-12-11x").text == "x @2026-12-11x")
    for punct in [",", ";", ".", ")"] {
        let t = task("- [ ] x @2026-12-11\(punct) y")
        #expect(t.due == due("2026-12-11"), "\(punct)")
        #expect(t.text == "x\(punct) y")
    }
}

@Test func firstDueWins() {
    let t = task("- [ ] x @2026-12-11 y @2026-12-12 !")
    #expect(t.due == due("2026-12-11"))
    #expect(t.hasExtraDueDates)
    #expect(t.text == "x y @2026-12-12")
    #expect(!task("- [ ] x @2026-12-11").hasExtraDueDates)
}

@Test func priorityOnlyAsStandaloneWord() {
    #expect(task("- [ ] Hurá!").priority == nil)
    #expect(task("- [ ] Hurá!").text == "Hurá!")
    #expect(task("- [ ] x !!!!").priority == nil)
    #expect(task("- [ ] x a!b").priority == nil)
    #expect(task("- [ ] x https://example.com/a!!").priority == nil)
    #expect(task("- [ ] ! x").priority == .low)
    #expect(task("- [ ] x !!!").priority == .high)
    #expect(task("- [ ] x !! y").text == "x y")
    #expect(task("- [ ] x !!, y").priority == nil)
}

@Test func recurrence() {
    #expect(task("- [ ] x every day").recurrence == .interval(count: 1, unit: .day))
    #expect(task("- [ ] x every 2 weeks").recurrence == .interval(count: 2, unit: .week))
    #expect(task("- [ ] x every 3 months").recurrence == .interval(count: 3, unit: .month))
    #expect(task("- [ ] x every year").recurrence == .interval(count: 1, unit: .year))
    #expect(task("- [ ] x Every Week").recurrence == .interval(count: 1, unit: .week))
    #expect(task("- [ ] x EVERY 2 DAYS").recurrence == .interval(count: 2, unit: .day))
    #expect(task("- [ ] x every mon,thu").recurrence == .weekdays([.mon, .thu]))
    #expect(task("- [ ] x every Monday,Friday").recurrence == .weekdays([.mon, .fri]))
    #expect(task("- [ ] x every sun").recurrence == .weekdays([.sun]))
    #expect(task("- [ ] x every mon,thu #a").tags == ["a"])
    #expect(task("- [ ] x every mon,thu #a").text == "x")
}

@Test func recurrenceNegatives() {
    #expect(task("- [ ] x every 2").recurrence == nil)
    #expect(task("- [ ] x every 2").text == "x every 2")
    #expect(task("- [ ] x every 0 days").recurrence == nil)
    #expect(task("- [ ] x every dayx").recurrence == nil)
    #expect(task("- [ ] x every  week").recurrence == nil)
    #expect(task("- [ ] x everyday").recurrence == nil)
    #expect(task("- [ ] x every foo").recurrence == nil)
    #expect(task("- [ ] x every 99999 days").recurrence == nil)
}

@Test func tags() {
    let t = task("- [ ] x #kolo #a-b_c/d1 #2fast #")
    #expect(t.tags == ["kolo", "a-b_c/d1"])
    #expect(t.text == "x #2fast #")
    #expect(task("- [ ] x C#").tags.isEmpty)
    #expect(task("- [ ] x #štítek").tags == ["štítek"])
    #expect(task("- [ ] x #a!").tags.isEmpty)
    #expect(task("- [ ] x #a.").tags == ["a"])
}

@Test func tokensInAnyOrder() {
    let t = task("- [ ] #a !! every week @2026-12-11 09:30 done:2026-12-10 text here")
    #expect(t.text == "text here")
    #expect(t.tags == ["a"])
    #expect(t.priority == .medium)
    #expect(t.recurrence == .interval(count: 1, unit: .week))
    #expect(t.due == due("2026-12-11", 9, 30))
    #expect(t.completedOn == date("2026-12-10"))
    let u = task("- [ ] a @2026-12-11 b #t c !!! d")
    #expect(u.text == "a b c d")
}

@Test func blockID() {
    let t = task("- [ ] x @2026-12-11 ^abc-1")
    #expect(t.blockID == "abc-1")
    #expect(t.text == "x")
    #expect(t.due == due("2026-12-11"))
    #expect(task("- [ ] x ^").blockID == nil)
    #expect(task("- [ ] x a^b").blockID == nil)
}

@Test func doneTokenNeedsValidDate() {
    #expect(task("- [x] a done:2026-02-30").completedOn == nil)
    #expect(task("- [x] a xdone:2026-02-01").completedOn == nil)
    #expect(task("- [x] a done:2026-02-01x").completedOn == nil)
}

// MARK: Protected regions

@Test func tokensNotInInlineCode() {
    #expect(task("- [x] a `done:2026-01-01` b").completedOn == nil)
    #expect(task("- [ ] a `@2026-01-01` b").due == nil)
    #expect(task("- [ ] a ``x ` @2026-01-01 y`` b").due == nil)
    #expect(task("- [ ] a ```!! #tag every week```").priority == nil)
    #expect(task("- [ ] a `x` @2026-01-01").due == due("2026-01-01"))
    // unclosed backtick is plain text
    #expect(task("- [ ] a ` @2026-01-01").due == due("2026-01-01"))
    #expect(task("- [ ] a ``x` @2026-01-01").due == due("2026-01-01"))
    #expect(task("- [ ] a `x` #tag").tags == ["tag"])
    #expect(task("- [ ] a `x #t y` #tag").tags == ["tag"])
}

@Test func tokensNotInLinks() {
    #expect(task("- [ ] a [b](http://x/y done:2026-01-01) c").completedOn == nil)
    #expect(task("- [ ] a [b @2026-01-01](x) c").due == nil)
    #expect(task("- [ ] a [[Note #tag]] c").tags.isEmpty)
    #expect(task("- [ ] a https://example.com/#frag").tags.isEmpty)
    #expect(task("- [ ] a <https://example.com/ !!> c").priority == nil)
    #expect(task("- [ ] a www.x.cz/#a b").tags.isEmpty)
    #expect(task("- [ ] a [b](x) @2026-01-01").due == due("2026-01-01"))
    #expect(task("- [ ] a %% @2026-01-01 %% b").due == nil)
}

@Test func tokensCannotSwallowCodeSpan() {
    // a recurrence token must not extend into protected text
    #expect(task("- [ ] a every `week`").recurrence == nil)
}

// MARK: Line endings, unicode, robustness

@Test func lineEndings() {
    for ending in ["\n", "\r\n", "\r", ""] {
        let t = task("- [ ] a @2026-12-11 !!" + ending)
        #expect(t.lineEnding == ending)
        #expect(t.due == due("2026-12-11"))
        #expect(t.priority == .medium)
        #expect(t.text == "a")
        #expect(t.rendered == "- [ ] a @2026-12-11 !!" + ending)
        var e = t
        e.setPriority(nil)
        #expect(e.rendered == "- [ ] a @2026-12-11" + ending)
        e.setState(.done, completedOn: date("2026-12-10"))
        #expect(e.rendered == "- [x] a @2026-12-11 done:2026-12-10" + ending)
    }
}

@Test func unicodeTextSurvives() {
    var t = task("- [ ] Žluťoučký kůň 🐎 úpěl @2026-12-11 ďábelské ódy")
    #expect(t.text == "Žluťoučký kůň 🐎 úpěl ďábelské ódy")
    t.setDue(due("2026-12-12", 8, 5))
    #expect(t.source == "- [ ] Žluťoučký kůň 🐎 úpěl @2026-12-12 08:05 ďábelské ódy")
}

@Test func combiningCharactersDoNotBreakOffsets() {
    var t = task("- [ ] e\u{301}\u{301} @2026-12-11 \u{1F468}\u{200D}\u{1F469}")
    t.setPriority(.high)
    #expect(t.source == "- [ ] e\u{301}\u{301} @2026-12-11 \u{1F468}\u{200D}\u{1F469} !!!")
}

@Test func garbageNeverCrashes() {
    let inputs = [
        "- [ ] @", "- [ ] @2026", "- [ ] @2026-12-1", "- [ ] done:", "- [ ] every", "- [ ] every ", "- [ ] every 2 ",
        "- [ ] #", "- [ ] `", "- [ ] ``", "- [ ] [", "- [ ] [[", "- [ ] [a](", "- [ ] <", "- [ ] %%", "- [ ] \\",
        "- [ ] ^", "- [ ] @2026-12-11 ", "- [ ] @2026-12-11 9:", "- [ ] @2026-12-11 9:3", "- [ ] \u{0}",
        "- [ ] \u{FFFD}",
    ]
    for line in inputs {
        _ = TaskItem.parse(line: line)
        _ = TaskItem.parseAll(in: line)
    }
}

// MARK: Editing

@Test func roundTripUnchanged() {
    let lines = [
        "- [ ] Zavolat do servisu @2026-12-11 9:30 !!",
        "-   [x]\tfoo   @2026-12-11   bar  done:2026-12-10   ",
        "  * [@] a  `@2026-01-01`  ^id",
        "> - [ ] quote @2026-12-11\r\n",
        "1. [X] Done",
        "- [ ] x @2026-02-30 !!!! every 2",
    ]
    for line in lines {
        let t = task(line)
        #expect(t.rendered == line)
        var e = t
        e.setDue(t.due)
        e.setPriority(t.priority)
        e.setDone(t.completedOn)
        e.setState(t.state)
        #expect(e.rendered == line)
    }
}

@Test func setStateChangesOnlyMarker() {
    var t = task("-   [ ]\tfoo  @2026-12-11   #a")
    t.setState(.inProgress)
    #expect(t.source == "-   [@]\tfoo  @2026-12-11   #a")
    t.setState(.cancelled)
    #expect(t.source == "-   [-]\tfoo  @2026-12-11   #a")
    t.setState(.open)
    #expect(t.source == "-   [ ]\tfoo  @2026-12-11   #a")
}

@Test func completeAddsDoneAndReopenRemovesIt() {
    let today = date("2026-12-10")
    var t = task("- [ ] a @2026-12-11 !!")
    t.setState(.done, completedOn: today)
    #expect(t.source == "- [x] a @2026-12-11 !! done:2026-12-10")
    #expect(t.completedOn == today)
    t.setState(.open)
    #expect(t.source == "- [ ] a @2026-12-11 !!")
    #expect(t.completedOn == nil)
}

@Test func completeKeepsBlockIDLast() {
    var t = task("- [ ] a @2026-12-11  ^id")
    t.setState(.done, completedOn: date("2026-12-10"))
    #expect(t.source == "- [x] a @2026-12-11 done:2026-12-10  ^id")
    #expect(t.blockID == "id")
    t.setState(.open)
    #expect(t.source == "- [ ] a @2026-12-11  ^id")
}

@Test func completeKeepsExistingDoneAndUppercase() {
    var t = task("- [X] a done:2026-01-01")
    t.setState(.done, completedOn: date("2026-12-10"))
    #expect(t.source == "- [X] a done:2026-01-01")
    var u = task("- [ ] a done:2026-01-01")
    u.setState(.done, completedOn: date("2026-12-10"))
    #expect(u.source == "- [x] a done:2026-01-01")
    var c = task("- [x] a done:2026-01-01")
    c.setState(.cancelled)
    #expect(c.source == "- [-] a")
}

@Test func completeWithoutDateAddsNothing() {
    var t = task("- [ ] a")
    t.setState(.done)
    #expect(t.source == "- [x] a")
}

@Test func doneInsideCodeIsNotRemoved() {
    var t = task("- [x] a `done:2026-01-01` done:2026-02-02")
    t.setState(.open)
    #expect(t.source == "- [ ] a `done:2026-01-01`")
    var u = task("- [x] a `done:2026-01-01`")
    u.setState(.open)
    #expect(u.source == "- [ ] a `done:2026-01-01`")
}

@Test func setDueReplacesAddsRemoves() {
    var t = task("- [ ] a  @2026-12-11 9:30  #t")
    t.setDue(due("2026-12-12"))
    #expect(t.source == "- [ ] a  @2026-12-12  #t")
    t.setDue(due("2026-12-13", 7, 5))
    #expect(t.source == "- [ ] a  @2026-12-13 07:05  #t")
    t.setDue(nil)
    #expect(t.source == "- [ ] a  #t")
    t.setDue(due("2026-01-02"))
    #expect(t.source == "- [ ] a  #t @2026-01-02")
    #expect(t.due == due("2026-01-02"))
}

@Test func setDueKeepsUnnormalizedTimeWhenUnchanged() {
    var t = task("- [ ] a @2026-12-11 9:30")
    t.setDue(due("2026-12-11", 9, 30))
    #expect(t.source == "- [ ] a @2026-12-11 9:30")
}

@Test func removeFirstTokenInTextAndOnlyToken() {
    var t = task("- [ ] @2026-12-11 a")
    t.setDue(nil)
    #expect(t.source == "- [ ] a")
    var u = task("- [ ] @2026-12-11")
    u.setDue(nil)
    #expect(u.source == "- [ ] ")
    var v = task("- [ ] a @2026-12-11 ^id")
    v.setDue(nil)
    #expect(v.source == "- [ ] a ^id")
}

@Test func setDueOnlyTouchesFirstDue() {
    var t = task("- [ ] a @2026-12-11 b @2026-12-12")
    t.setDue(due("2026-01-01"))
    #expect(t.source == "- [ ] a @2026-01-01 b @2026-12-12")
    t.setDue(nil)
    #expect(t.source == "- [ ] a b @2026-12-12")
}

@Test func setPriority() {
    var t = task("- [ ] a ! b")
    t.setPriority(.high)
    #expect(t.source == "- [ ] a !!! b")
    t.setPriority(nil)
    #expect(t.source == "- [ ] a b")
    t.setPriority(.low)
    #expect(t.source == "- [ ] a b !")
    var u = task("- [ ] Hurá!")
    u.setPriority(.medium)
    #expect(u.source == "- [ ] Hurá! !!")
}

@Test func addTokenToEmptyAndTrailingSpaceLines() {
    var t = task("- [ ]")
    t.setDue(due("2026-12-11"))
    #expect(t.source == "- [ ] @2026-12-11")
    var u = task("- [ ] a   ")
    u.setPriority(.low)
    #expect(u.source == "- [ ] a !   ")
}

@Test func editsKeepStructure() {
    let text = "- [ ] a\n  - [ ] b\n  - note\n"
    var tasks = TaskItem.parseAll(in: text)
    tasks[0].setPriority(.low)
    #expect(tasks[0].subtaskCount == 1)
    #expect(tasks[0].attachedText.count == 1)
    #expect(tasks[0].lineNumber == 0)
}

// MARK: Dates

@Test func taskDateValidation() {
    #expect(TaskDate(year: 2026, month: 2, day: 29) == nil)
    #expect(TaskDate(year: 2026, month: 0, day: 1) == nil)
    #expect(TaskDate(year: 0, month: 1, day: 1) == nil)
    #expect(TaskDate("2026-1-01") == nil)
    #expect(TaskDate("2026-12-11")?.description == "2026-12-11")
    #expect(TaskDate("0001-01-01")?.description == "0001-01-01")
    #expect(date("2026-12-10") < date("2026-12-11"))
    #expect(due("2026-12-10") < due("2026-12-10", 0, 0))
    #expect(due("2026-12-10", 9) < due("2026-12-10", 10))
}

// MARK: Documents

@Test func documentSubtasksAndAttachedText() {
    let note = """
        # Plan
        - [ ] parent @2026-12-11
          - [x] child 1
          - [ ] child 2
            - [ ] grandchild
            - detail under child 2
          - plain note under parent
        - [ ] second
        text outside
        - [ ] third
        """
    let tasks = TaskItem.parseAll(in: note)
    #expect(tasks.map(\.text) == ["parent", "child 1", "child 2", "grandchild", "second", "third"])
    #expect(tasks.map(\.lineNumber) == [1, 2, 3, 4, 7, 9])
    #expect(tasks.map(\.parentIndex) == [nil, 0, 0, 2, nil, nil])
    #expect(tasks[0].subtaskCount == 2)
    #expect(tasks[0].completedSubtaskCount == 1)
    #expect(tasks[2].subtaskCount == 1)
    #expect(tasks[0].attachedText.map(\.text) == ["  - plain note under parent"])
    #expect(tasks[2].attachedText.map(\.text) == ["    - detail under child 2"])
    // A line without indentation after a task is a lazy continuation of its text, a blank line ends it.
    #expect(tasks[4].attachedText.map(\.text) == ["text outside"])
    let ended = TaskItem.parseAll(in: "- [ ] second\n\ntext outside\n- [ ] third\n")
    #expect(ended.map(\.attachedText.count) == [0, 0])
}

@Test func documentBlankLinesDoNotBreakAttachment() {
    let tasks = TaskItem.parseAll(in: "- [ ] a\n\n  - note\n\n  - [ ] sub\n")
    #expect(tasks[0].attachedText.map(\.text) == ["  - note"])
    #expect(tasks[1].parentIndex == 0)
}

@Test func documentSkipsCodeAndComments() {
    let note = """
        - [ ] one
        ```
        - [ ] in code
        ```
        ~~~swift
        - [ ] in tilde code
        ~~~
        %% - [ ] not inline %%
        %%
        - [ ] in comment
        %%
        - [ ] two
        > - [ ] quoted
        > [!note]
        > - [ ] in callout
        """
    let tasks = TaskItem.parseAll(in: note)
    #expect(tasks.map(\.text) == ["one", "two", "quoted", "in callout"])
}

@Test func documentFenceNeedsLongEnoughClose() {
    let note = "````\n```\n- [ ] still code\n````\n- [ ] real\n"
    #expect(TaskItem.parseAll(in: note).map(\.text) == ["real"])
}

@Test func documentUnclosedCommentIsPlainText() {
    let note = "- [ ] a %% unclosed\n- [ ] b\n"
    #expect(TaskItem.parseAll(in: note).map(\.text) == ["a %% unclosed", "b"])
}

@Test func documentCRLF() {
    let note = "- [ ] a\r\n  - [ ] b @2026-12-11\r\n- [ ] c\r\n"
    let tasks = TaskItem.parseAll(in: note)
    #expect(tasks.map(\.text) == ["a", "b", "c"])
    #expect(tasks[1].due == due("2026-12-11"))
    #expect(tasks[1].subtaskCount == 0)
    #expect(tasks[0].subtaskCount == 1)
}

@Test func editInDocumentChangesOnlyThatLine() {
    let note = "intro\r\n- [ ] a @2026-12-11\r\n- [ ] b\r\n\r\nlast"
    let new = TaskItem.edit(in: note, line: 1) { $0.setState(.done, completedOn: date("2026-12-10")) }
    #expect(new == "intro\r\n- [x] a @2026-12-11 done:2026-12-10\r\n- [ ] b\r\n\r\nlast")
    let last = TaskItem.edit(in: "- [ ] a", line: 0) { $0.setPriority(.high) }
    #expect(last == "- [ ] a !!!")
    let mixed = TaskItem.edit(in: "a\r- [ ] x\n- [ ] y\r\n", line: 1) { $0.setPriority(.low) }
    #expect(mixed == "a\r- [ ] x !\n- [ ] y\r\n")
}

@Test func editRejectsBadLines() {
    let note = "- [ ] a\n```\n- [ ] code\n```\ntext\n"
    #expect(TaskItem.edit(in: note, line: -1) { _ in } == nil)
    #expect(TaskItem.edit(in: note, line: 99) { _ in } == nil)
    #expect(TaskItem.edit(in: note, line: Int.max) { _ in } == nil)
    #expect(TaskItem.edit(in: note, line: Int.min) { _ in } == nil)
    #expect(TaskItem.edit(in: note, line: 2) { _ in } == nil)
    #expect(TaskItem.edit(in: note, line: 4) { _ in } == nil)
    #expect(TaskItem.edit(in: "", line: 0) { _ in } == nil)
    #expect(TaskItem.edit(in: note, line: 0) { _ in } == note)
}

@Test func parseAllRoundTrip() {
    let note = "- [ ] a @2026-12-11 !!\n  - [x] b done:2026-12-10\n\n- [@] c  #t\n"
    var rebuilt = ""
    for line in note.split(separator: "\n", omittingEmptySubsequences: false).dropLast() {
        rebuilt += (TaskItem.parse(line: String(line))?.rendered ?? String(line)) + "\n"
    }
    #expect(rebuilt == note)
}

// swiftlint:enable identifier_name
