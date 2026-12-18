import Testing

@testable import TasksKit

@Suite struct QuickTaskDraftTests {
    @Test func tokensTypedIntoTheLineShowInTheChips() {
        let draft = QuickTaskDraft(text: "Pay rent @2026-12-20 !! every week #home")
        #expect(draft.due == TaskDue(date: TaskDate(year: 2026, month: 12, day: 20)!))
        #expect(draft.priority == .medium)
        #expect(draft.recurrence == .interval(count: 1, unit: .week))
        #expect(draft.tags == ["home"])
        #expect(draft.title == "Pay rent")
    }

    @Test func plainTextHasNoTokens() {
        let draft = QuickTaskDraft(text: "Hurá! Call Anna")
        #expect(draft.due == nil && draft.priority == nil && draft.recurrence == nil && draft.tags.isEmpty)
        #expect(draft.line == "Hurá! Call Anna")
    }

    @Test func aChipWritesItsTokenAndLeavesTheRest() {
        var draft = QuickTaskDraft(text: "Call Anna")
        draft.setDue(TaskDue(date: TaskDate(year: 2026, month: 12, day: 20)!))
        draft.setPriority(.high)
        draft.setRecurrence(.interval(count: 1, unit: .month))
        #expect(draft.text == "Call Anna @2026-12-20 !!! every month")
        #expect(draft.due?.date.day == 20 && draft.priority == .high)
    }

    @Test func aChipReplacesAndRemovesItsToken() {
        var draft = QuickTaskDraft(text: "Call @2026-12-20 Anna !")
        draft.setDue(TaskDue(date: TaskDate(year: 2026, month: 12, day: 21)!))
        draft.setPriority(nil)
        #expect(draft.text == "Call @2026-12-21 Anna")
        draft.setDue(nil)
        #expect(draft.text == "Call Anna")
    }

    @Test func aChipOnAnEmptyLineWorksAndTheLineIsNotAddableWithoutText() {
        var draft = QuickTaskDraft(text: "")
        draft.setPriority(.low)
        #expect(draft.text == "!")
        #expect(draft.line == nil)
    }

    @Test func tagsAreAddedOnceAndRemoved() {
        var draft = QuickTaskDraft(text: "Buy milk")
        draft.addTag("#Shop")
        draft.addTag("shop")
        draft.addTag("home")
        #expect(draft.text == "Buy milk #Shop #home")
        draft.removeTag("shop")
        #expect(draft.text == "Buy milk #home")
        draft.addTag("two words")
        draft.addTag("  ")
        #expect(draft.tags == ["home"])
    }

    @Test func aTagGoesBeforeTheBlockID() {
        var draft = QuickTaskDraft(text: "Zavolat ^abc")
        draft.addTag("prace")
        #expect(draft.text == "Zavolat #prace ^abc")
        #expect(draft.tags == ["prace"])
        var item = TaskItem.parse(line: "- [ ] " + draft.text)
        #expect(item?.blockID == "abc")
        item?.addTag("dom")
        #expect(item?.source == "- [ ] Zavolat #prace #dom ^abc")
    }

    @Test func onlyTagsTheParserReadsAreRemoved() {
        var draft = QuickTaskDraft(text: "Ověřit `foo #prace bar` #prace")
        #expect(draft.tags == ["prace"])
        draft.removeTag("prace")
        #expect(draft.text == "Ověřit `foo #prace bar`")
        #expect(draft.tags.isEmpty)
        draft.removeTag("prace")
        #expect(draft.text == "Ověřit `foo #prace bar`")
    }

    @Test func aTagWithPunctuationOrATabIsRemoved() {
        var comma = QuickTaskDraft(text: "Buy milk #home, now")
        #expect(comma.tags == ["home"])
        comma.removeTag("home")
        #expect(comma.tags.isEmpty)
        #expect(comma.text.hasPrefix("Buy milk") && comma.text.hasSuffix("now"))
        var tab = QuickTaskDraft(text: "Buy milk\t#home")
        #expect(tab.tags == ["home"])
        tab.removeTag("home")
        #expect(tab.tags.isEmpty && tab.title == "Buy milk")
    }

    @Test func lineBreaksBecomeSpaces() {
        #expect(QuickTaskDraft(text: "Call\nAnna").text == "Call Anna")
    }

    @Test func returnClosesAndCommandReturnKeepsTheWindow() {
        #expect(QuickTaskKey.addAndClose.closesWindow)
        #expect(!QuickTaskKey.addAndKeepOpen.closesWindow)
    }
}
