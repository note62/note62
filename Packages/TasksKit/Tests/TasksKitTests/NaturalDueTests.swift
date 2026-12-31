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

    /// Today is Friday 2026-12-18, the next one is the 25th: the date behind the day counts, not the day.
    @Test func aDateBehindTheDayOfTheWeekCounts() {
        #expect(replaced("Schůzka v pátek 15. 1.", Self.cs) == "Schůzka v pátek @2027-01-15")
        #expect(replaced("Schůzka pátek, 15.1.2027", Self.cs) == "Schůzka pátek, @2027-01-15")
        #expect(replaced("Meeting on Friday 1/15", Self.en) == "Meeting on Friday @2027-01-15")
        #expect(replaced("Meeting Friday, 1/15/2027", Self.en) == "Meeting Friday, @2027-01-15")
    }

    /// A month in words is not read; the nearest Friday would be a wrong date.
    @Test(arguments: [
        ("Schůzka v pátek 15. ledna", cs), ("Schůzka v pátek, 1. září", cs), ("Meeting on Friday, January 15", en),
        ("Meeting Friday 15 January", en), ("Meeting Friday Jan 15th", en), ("Meeting Friday the 15th of January", en),
    ])
    func aDateInWordsBehindTheDayOfTheWeekIsLeftAlone(text: String, locale: Locale) {
        #expect(replaced(text, locale) == nil)
    }

    @Test func aNumberBehindTheDayOfTheWeekThatIsNoDateChangesNothing() {
        #expect(replaced("Schůzka v pátek 14.30", Self.cs) == "Schůzka @2026-12-25 14.30")
        #expect(replaced("Schůzka v pátek 15 lidí", Self.cs) == "Schůzka @2026-12-25 15 lidí")
        #expect(replaced("Meeting on Friday 2 pm", Self.en) == "Meeting @2026-12-25 2 pm")
        #expect(replaced("Meeting on Friday, may be late", Self.en) == "Meeting @2026-12-25 , may be late")
        #expect(replaced("Friday 10 decent chairs", Self.en) == "@2026-12-25 10 decent chairs")
    }

    /// A number that belongs to the name of a file is no date, so the day of the week still counts.
    @Test func aFileNameBehindTheDayOfTheWeekChangesNothing() {
        #expect(replaced("Review on Friday 1/15-report.pdf", Self.en) == "Review @2026-12-25 1/15-report.pdf")
        #expect(replaced("Projít v pátek 15.1.2027_zápis.pdf", Self.cs) == "Projít @2026-12-25 15.1.2027_zápis.pdf")
    }

    @Test func eachLanguageReadsOnlyItsOwnWords() {
        #expect(replaced("Call Anna zítra", Self.en) == nil)
        #expect(replaced("Call Anna tomorrow", Self.cs) == nil)
    }

    @Test func anotherLanguageUsesTheEnglishTable() {
        #expect(replaced("Call Anna tomorrow", Locale(identifier: "it_IT")) == "Call Anna @2026-12-19")
        #expect(NaturalDue.table(for: Locale(identifier: "cs_CZ")).language == "cs")
        #expect(NaturalDue.table(for: Locale(identifier: "en_GB")).language == "en")
    }

    // MARK: German, Spanish and French

    private func replaced(_ text: String, _ table: NaturalDueTable) -> String? {
        let locale = Locale(identifier: table.language)
        guard let found = NaturalDue.find(in: text, today: Self.today, locale: locale, table: table) else { return nil }
        return text.replacingCharacters(in: found.range, with: "@\(found.date)")
    }

    @Test(arguments: [
        ("Anna heute anrufen", "Anna @2026-12-18 anrufen"), ("Morgen Milch kaufen", "@2026-12-19 Milch kaufen"),
        ("Putzen übermorgen", "Putzen @2026-12-20"), ("Bericht nächste Woche", "Bericht @2026-12-25"),
        ("Bericht in einer Woche", "Bericht @2026-12-25"), ("Treffen am Montag", "Treffen @2026-12-21"),
        ("Treffen am Dienstag", "Treffen @2026-12-22"), ("Antworten in 3 Tagen", "Antworten @2026-12-21"),
        ("Prüfung in 2 Wochen", "Prüfung @2027-01-01"), ("Geschenk 24.12.", "Geschenk @2026-12-24"),
        ("Montag Morgen anrufen", "@2026-12-21 Morgen anrufen"), ("Kaffee am Morgen", nil), ("Müll jeden Montag", nil),
        ("Guten Morgen sagen", nil), ("Bericht in 3 Teilen", nil), ("Bericht uebermorgen", "Bericht @2026-12-20"),
        ("Ab nächster Woche üben", "Ab @2026-12-25 üben"), ("Bericht in der nächsten Woche", "Bericht @2026-12-25"),
        ("Treffen Montag 14.30 Uhr", "Treffen @2026-12-21 14.30 Uhr"),
        ("Treffen am Freitag, 15.1.", "Treffen am Freitag, @2027-01-15"), ("Treffen am Freitag, 15. Januar", nil),
        ("Treffen am Freitag, den 15. März", nil), ("Bericht vom letzten Montag", nil),
        ("Müll jeden zweiten Montag", nil), ("Am nächsten Morgen lüften", nil),
    ])
    func german(text: String, expected: String?) {
        #expect(replaced(text, NaturalDue.german) == expected)
    }

    @Test(arguments: [
        ("Llamar a Ana hoy", "Llamar a Ana @2026-12-18"), ("Comprar leche mañana", "Comprar leche @2026-12-19"),
        ("Limpiar pasado mañana", "Limpiar @2026-12-20"), ("Informe la próxima semana", "Informe @2026-12-25"),
        ("Informe la semana que viene", "Informe @2026-12-25"), ("Reunión el lunes", "Reunión @2026-12-21"),
        ("Reunión el miércoles", "Reunión @2026-12-23"), ("Reunión este sábado", "Reunión @2026-12-19"),
        ("Responder dentro de 3 días", "Responder @2026-12-21"), ("Revisar en 2 semanas", "Revisar @2027-01-01"),
        ("Mañana por la mañana correr", "@2026-12-19 por la mañana correr"), ("Regalo 24/12", "Regalo @2026-12-24"),
        ("Correr por la mañana", nil), ("Basura cada lunes", nil), ("Clase los martes", nil),
        ("Viaje a Santo Domingo", nil), ("Informe la semana próxima", "Informe @2026-12-25"),
        ("Llamar el lunes a las 10", "Llamar @2026-12-21 a las 10"), ("Acta de mañana", "Acta de @2026-12-19"),
        ("Revisar el acta del lunes pasado", nil), ("Acta del pasado lunes", nil),
        ("Gimnasio de lunes a viernes", nil), ("Comprar velas para Viernes Santo", nil),
        ("Compras del Viernes Negro", nil), ("Café a media mañana", nil),
        ("Reunión el viernes 15/1", "Reunión el viernes @2027-01-15"), ("Reunión el viernes 15 de enero", nil),
        ("Llamar el martes, pasado mañana no", "Llamar @2026-12-22, pasado mañana no"),
    ])
    func spanish(text: String, expected: String?) {
        #expect(replaced(text, NaturalDue.spanish) == expected)
    }

    @Test(arguments: [
        ("Appeler Anne aujourd'hui", "Appeler Anne @2026-12-18"), ("Appeler aujourd’hui", "Appeler @2026-12-18"),
        ("Acheter du lait demain", "Acheter du lait @2026-12-19"), ("Ménage après-demain", "Ménage @2026-12-20"),
        ("Ménage après demain", "Ménage @2026-12-20"), ("Rapport la semaine prochaine", "Rapport @2026-12-25"),
        ("Rapport dans une semaine", "Rapport @2026-12-25"), ("Réunion lundi", "Réunion @2026-12-21"),
        ("Réunion ce mardi", "Réunion @2026-12-22"), ("Réunion jeudi", "Réunion @2026-12-24"),
        ("Répondre dans 3 jours", "Répondre @2026-12-21"), ("Bilan dans 2 semaines", "Bilan @2027-01-01"),
        ("Cadeau 24/12", "Cadeau @2026-12-24"), ("Poubelles chaque lundi", nil), ("Lire la note d'aujourd'hui", nil),
        ("Le lendemain", nil), ("Appeler aujourdhui", "Appeler @2026-12-18"),
        ("Rapport d'ici 3 jours", "Rapport @2026-12-21"), ("Rapport sous 8 jours", "Rapport @2026-12-26"),
        ("Rapport dans quinze jours", "Rapport @2027-01-01"),
        ("Réunion lundi en ville", "Réunion @2026-12-21 en ville"),
        ("Réunion lundi de 9 h à 10 h", "Réunion @2026-12-21 de 9 h à 10 h"),
        ("Réunion lundi 14 h", "Réunion @2026-12-21 14 h"), ("Réunion lundi 9h", "Réunion @2026-12-21 9h"),
        ("Réunion vendredi 15/01", "Réunion vendredi @2027-01-15"), ("Réunion vendredi 15 janvier", nil),
        ("Réunion vendredi 1er février", nil), ("Sortir les poubelles le lundi", nil),
        ("Compte rendu de lundi dernier", nil),
        ("Sport un lundi sur deux", nil), ("Sport du lundi au vendredi", nil), ("Réunion lundi en huit", nil),
        ("Préparer la réunion de demain", nil), ("Crêpes Mardi gras", nil), ("Messe mercredi des Cendres", nil),
        ("Poisson Vendredi saint", nil),
    ])
    func french(text: String, expected: String?) {
        #expect(replaced(text, NaturalDue.french) == expected)
    }

    /// "Next" before or behind a day changes nothing in any language: the day is the nearest one, the word stays.
    @Test func nextFridayIsTheNearestOne() {
        #expect(replaced("Meeting next Friday", Self.en) == "Meeting next @2026-12-25")
        #expect(replaced("Schůzka příští pátek", Self.cs) == "Schůzka příští @2026-12-25")
        #expect(replaced("Treffen nächsten Freitag", NaturalDue.german) == "Treffen nächsten @2026-12-25")
        #expect(replaced("Reunión próximo viernes", NaturalDue.spanish) == "Reunión próximo @2026-12-25")
        #expect(replaced("Réunion vendredi prochain", NaturalDue.french) == "Réunion @2026-12-25 prochain")
        #expect(replaced("Meeting next Monday", Self.en) == "Meeting next @2026-12-21")
        #expect(replaced("Treffen nächsten Montag", NaturalDue.german) == "Treffen nächsten @2026-12-21")
    }

    /// The table is chosen by the language of the app; one that is only prepared (docs/24) is not read.
    @Test func theLanguagesOfTheAppAreRead() {
        #expect(Set(NaturalDue.prepared.map(\.language)).isDisjoint(with: NaturalDue.tables.map(\.language)))
        #expect(replaced("Anna morgen anrufen", Locale(identifier: "de_DE")) == "Anna @2026-12-19 anrufen")
        #expect(replaced("Llamar a Ana mañana", Locale(identifier: "es_MX")) == "Llamar a Ana @2026-12-19")
        #expect(replaced("Appeler Anna demain", Locale(identifier: "fr_CA")) == "Appeler Anna @2026-12-19")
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
