import Foundation
import Testing

@testable import TasksKit

/// "Today" is fixed: Friday 2026-12-18, so no test depends on the clock.
@Suite struct NaturalDueTests {
    static let today = TaskDate(year: 2026, month: 12, day: 18)!
    static let cs = Locale(identifier: "cs_CZ")
    static let en = Locale(identifier: "en_US")

    private func day(_ year: Int, _ month: Int, _ day: Int) -> TaskDate {
        TaskDate(year: year, month: month, day: day)!
    }

    private func replaced(_ text: String, _ locale: Locale) -> String? {
        NaturalDue.replacing(in: text, today: Self.today, locale: locale)?.text
    }

    @Test func todayIsAFriday() {
        #expect(Self.today.weekday == .fri)
    }

    // MARK: Czech

    @Test func czechRelativeDays() {
        #expect(replaced("Zavolat Anně dnes", Self.cs) == "Zavolat Anně @2026-12-18")
        #expect(replaced("Koupit mléko zítra", Self.cs) == "Koupit mléko @2026-12-19")
        #expect(replaced("Zítra koupit mléko", Self.cs) == "@2026-12-19 koupit mléko")
        #expect(replaced("Úklid pozítří", Self.cs) == "Úklid @2026-12-20")
        #expect(replaced("Report příští týden", Self.cs) == "Report @2026-12-25")
        #expect(replaced("Report za týden", Self.cs) == "Report @2026-12-25")
    }

    @Test func czechWeekdaysAreTheNextOneAndTakeTheirPreposition() {
        #expect(replaced("Schůzka v pondělí", Self.cs) == "Schůzka @2026-12-21")
        #expect(replaced("Schůzka ve čtvrtek", Self.cs) == "Schůzka @2026-12-24")
        #expect(replaced("Úklid v sobotu", Self.cs) == "Úklid @2026-12-19")
        #expect(replaced("Výlet v neděli", Self.cs) == "Výlet @2026-12-20")
        // Today is a Friday: the next Friday is in a week.
        #expect(replaced("Hodit do schránky v pátek", Self.cs) == "Hodit do schránky @2026-12-25")
        #expect(replaced("Doplnit středu", Self.cs) == "Doplnit @2026-12-23")
    }

    @Test func czechInNDays() {
        #expect(replaced("Odpovědět za 3 dny", Self.cs) == "Odpovědět @2026-12-21")
        #expect(replaced("Odpovědět za 1 den", Self.cs) == "Odpovědět @2026-12-19")
        #expect(replaced("Odpovědět za 5 dní", Self.cs) == "Odpovědět @2026-12-23")
        #expect(replaced("Revize za 2 týdny", Self.cs) == "Revize @2027-01-01")
    }

    @Test func czechNumericDateIsDayFirstAndMovesToNextYearWhenPast() {
        #expect(replaced("Dárek 20. 12.", Self.cs) == "Dárek @2026-12-20")
        #expect(replaced("Dárek 24.12.", Self.cs) == "Dárek @2026-12-24")
        #expect(replaced("Dárek 5. 1.", Self.cs) == "Dárek @2027-01-05")
        #expect(replaced("Dárek 5. 1. 2028", Self.cs) == "Dárek @2028-01-05")
        #expect(replaced("Dárek 18. 12.", Self.cs) == "Dárek @2026-12-18")
    }

    // MARK: English

    @Test func englishRelativeDays() {
        #expect(replaced("Call Anna today", Self.en) == "Call Anna @2026-12-18")
        #expect(replaced("Buy milk Tomorrow", Self.en) == "Buy milk @2026-12-19")
        #expect(replaced("Report next week", Self.en) == "Report @2026-12-25")
        #expect(replaced("Report in a week", Self.en) == "Report @2026-12-25")
        #expect(replaced("Meeting on monday", Self.en) == "Meeting @2026-12-21")
        #expect(replaced("Meeting friday", Self.en) == "Meeting @2026-12-25")
        #expect(replaced("Reply in 3 days", Self.en) == "Reply @2026-12-21")
        #expect(replaced("Review in 2 weeks", Self.en) == "Review @2027-01-01")
        #expect(replaced("Review in 1 day", Self.en) == "Review @2026-12-19")
    }

    @Test func englishNumericDateIsMonthFirst() {
        #expect(replaced("Gift 12/20", Self.en) == "Gift @2026-12-20")
        #expect(replaced("Gift 1/5", Self.en) == "Gift @2027-01-05")
        #expect(replaced("Gift 1/5/2028", Self.en) == "Gift @2028-01-05")
    }

    @Test func eachLanguageReadsOnlyItsOwnWords() {
        #expect(replaced("Call Anna zítra", Self.en) == nil)
        #expect(replaced("Call Anna tomorrow", Self.cs) == nil)
    }

    @Test func anotherLanguageUsesTheEnglishTable() {
        #expect(replaced("Call Anna tomorrow", Locale(identifier: "de_DE")) == "Call Anna @2026-12-19")
        #expect(NaturalDue.table(for: Locale(identifier: "cs_CZ")).language == "cs")
        #expect(NaturalDue.table(for: Locale(identifier: "en_GB")).language == "en")
    }

    // MARK: What is left alone

    @Test func plainTextIsNotADate() {
        #expect(replaced("Koupit 1.5 kg mouky", Self.cs) == nil)
        #expect(replaced("Verze 2.3 vyjde", Self.en) == nil)
        #expect(replaced("Poznámka o dni a týdnu", Self.cs) == nil)
        #expect(replaced("Přijít za Annou", Self.cs) == nil)
        #expect(replaced("Come in 0 days", Self.en) == nil)
        #expect(replaced("Come in 3 pears", Self.en) == nil)
        #expect(replaced("Dnes   zítra", Self.cs) == "@2026-12-18   zítra")
    }

    @Test func tagsTokensAndCodeAreNotRead() {
        #expect(replaced("Úkol #zítra", Self.cs) == nil)
        #expect(replaced("Úkol @dnes", Self.cs) == nil)
        #expect(replaced("Spustit `dnes` skript", Self.cs) == nil)
        #expect(replaced("Úkol https://example.com/zitra", Self.cs) == nil)
    }

    @Test func aRepeatTheGrammarReadsIsNotBrokenByAWeekday() {
        #expect(replaced("Call Anna every Monday,Friday", Self.en) == nil)
        #expect(replaced("Call Anna every monday", Self.en) == nil)
        #expect(replaced("Call Anna every Monday tomorrow", Self.en) == "Call Anna every Monday @2026-12-19")
    }

    @Test func linksUrlsAndLongCodeSpansAreLeftAlone() {
        #expect(replaced("Read [tomorrow](https://example.com)", Self.en) == nil)
        #expect(replaced("Open https://example.com?q=tomorrow", Self.en) == nil)
        #expect(replaced("Run ``a tomorrow b`` now", Self.en) == nil)
        #expect(replaced("Read [link](https://example.com) tomorrow", Self.en)?.hasSuffix("@2026-12-19") == true)
    }

    @Test func addressesAndFileNamesAreLeftAlone() {
        #expect(replaced("Email tomorrow@example.com", Self.en) == nil)
        #expect(replaced("Open tomorrow_notes.md", Self.en) == nil)
        #expect(replaced("Open tomorrow.md", Self.en) == nil)
        #expect(replaced("Open notes_today", Self.en) == nil)
        #expect(replaced("Email me tomorrow.", Self.en) == "Email me @2026-12-19 .")
    }

    @Test func aTermBehindOpeningPunctuationGetsASpaceBeforeTheToken() {
        let draft = QuickTaskDraft(text: "Buy milk (tomorrow)").resolvingNaturalDue(today: Self.today, locale: Self.en)
        #expect(draft.due?.date == day(2026, 12, 19))
    }

    @Test func aPunctuationAfterTheDateIsKeptApart() {
        #expect(replaced("Koupit mléko zítra.", Self.cs) == "Koupit mléko @2026-12-19 .")
        let draft = QuickTaskDraft(text: "Koupit mléko zítra, chleba").resolvingNaturalDue(
            today: Self.today, locale: Self.cs)
        #expect(draft.due?.date == day(2026, 12, 19))
        #expect(draft.title.hasPrefix("Koupit mléko"))
    }

    @Test func theFirstDateInTheTextWins() {
        #expect(replaced("Dnes nebo zítra", Self.cs) == "@2026-12-18 nebo zítra")
        #expect(replaced("Poslat 20. 12. nebo zítra", Self.cs) == "Poslat @2026-12-20 nebo zítra")
    }

    // MARK: The draft

    @Test func theChipSeesTheTermAndAddingWritesTheToken() {
        let draft = QuickTaskDraft(text: "Zavolat v pátek !! #práce")
        #expect(draft.due == nil)
        #expect(draft.naturalDue(today: Self.today, locale: Self.cs)?.date == day(2026, 12, 25))
        let resolved = draft.resolvingNaturalDue(today: Self.today, locale: Self.cs)
        #expect(resolved.text == "Zavolat @2026-12-25 !! #práce")
        #expect(resolved.due?.date == day(2026, 12, 25))
        #expect(resolved.priority == .medium && resolved.tags == ["práce"])
    }

    @Test func aLineWithADateIsLeftAlone() {
        let draft = QuickTaskDraft(text: "Zavolat @2026-12-30 zítra")
        #expect(draft.naturalDue(today: Self.today, locale: Self.cs) == nil)
        #expect(draft.resolvingNaturalDue(today: Self.today, locale: Self.cs) == draft)
    }

    @Test func aLineWithOnlyATermHasNoTextOfItsOwn() {
        let resolved = QuickTaskDraft(text: "zítra").resolvingNaturalDue(today: Self.today, locale: Self.cs)
        #expect(resolved.text == "@2026-12-19")
        #expect(resolved.line == nil)
    }

    @Test func theMatchCoversTheWordInFrontOfTheTerm() {
        let text = "Schůzka v pátek ráno"
        let found = NaturalDue.find(in: text, today: Self.today, locale: Self.cs)
        #expect(found.map { String(text[$0.range]) } == "v pátek")
    }
}

@Suite struct TagCompletionTests {
    static let known = ["práce", "Prague", "home", "projekt/a", "Pražská"]

    @Test func theTagBeingTypedIsTheLastWord() {
        #expect(TagCompletion.query(in: "Call #pr") == "pr")
        #expect(TagCompletion.query(in: "#") == "")
        #expect(TagCompletion.query(in: "Call #pr ") == nil)
        #expect(TagCompletion.query(in: "Call pr") == nil)
        #expect(TagCompletion.query(in: "Call a#pr") == nil)
        #expect(TagCompletion.query(in: "Call #p!") == nil)
    }

    @Test func suggestionsStartWithWhatIsTypedIgnoringCaseAndAccents() {
        #expect(
            TagCompletion.suggestions(for: "Call #pr", known: Self.known) == [
                "práce", "Prague", "projekt/a", "Pražská",
            ])
        #expect(TagCompletion.suggestions(for: "Call #PRA", known: Self.known) == ["práce", "Prague", "Pražská"])
        #expect(TagCompletion.suggestions(for: "Call #pra", known: Self.known, limit: 1) == ["práce"])
        #expect(TagCompletion.suggestions(for: "#", known: Self.known).count == 5)
        #expect(TagCompletion.suggestions(for: "Call #zzz", known: Self.known).isEmpty)
        #expect(TagCompletion.suggestions(for: "Call anna", known: Self.known).isEmpty)
    }

    @Test func aTagTheLineHasAndATagTypedInFullAreNotOffered() {
        #expect(TagCompletion.suggestions(for: "Call #home #h", known: Self.known).isEmpty)
        #expect(TagCompletion.suggestions(for: "Call #home", known: Self.known).isEmpty)
        #expect(
            TagCompletion.suggestions(for: "Call #Prague #pr", known: Self.known) == ["práce", "projekt/a", "Pražská"])
    }

    @Test func aNameTheGrammarReadsAsAnotherTagIsNotOffered() {
        let known = ["project.v2", "project", "a b"]
        #expect(TagCompletion.suggestions(for: "Call #pro", known: known) == ["project"])
        #expect(TagCompletion.suggestions(for: "Call #a", known: known).isEmpty)
    }

    @Test func completingReplacesTheTypedTagAndLeavesTheRest() {
        #expect(TagCompletion.completing("Call Anna #pr", with: "práce") == "Call Anna #práce ")
        #expect(TagCompletion.completing("#", with: "home") == "#home ")
        #expect(TagCompletion.completing("Call Anna", with: "home") == "Call Anna")
        let done = QuickTaskDraft(text: TagCompletion.completing("Call #pr", with: "práce"))
        #expect(done.tags == ["práce"])
    }
}
