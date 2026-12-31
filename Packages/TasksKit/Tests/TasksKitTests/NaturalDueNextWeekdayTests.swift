import Foundation
import Testing

@testable import TasksKit

/// "Next Friday" is the Friday of the next calendar week (from Monday), and the whole phrase goes from the text.
@Suite struct NaturalDueNextWeekdayTests {
    /// Today, and the Monday of the week after it.
    static let days: [(today: String, monday: String)] = [
        ("2026-12-14", "2026-12-21"),  // Monday
        ("2026-12-16", "2026-12-21"),  // Wednesday
        ("2026-12-18", "2026-12-21"),  // Friday
        ("2026-12-20", "2026-12-21"),  // Sunday: the next week starts tomorrow
        ("2026-12-27", "2026-12-28"),  // Sunday: the next week goes over the turn of the year
        ("2026-12-31", "2027-01-04"),  // Thursday, the last day of the year
        ("2027-01-01", "2027-01-04"),  // Friday, the first day of the year
        ("2028-02-23", "2028-02-28"),  // Wednesday: the next week has a leap day
    ]

    /// The phrases for every day of the week from Monday, as they are said in each language.
    static let phrases: [(table: NaturalDueTable, phrases: [String])] = [
        (
            NaturalDue.czech,
            [
                "příští pondělí", "příští úterý", "příští středu", "příští čtvrtek", "příští pátek", "příští sobotu",
                "příští neděli",
            ]
        ),
        (
            NaturalDue.english,
            [
                "next Monday", "next Tuesday", "next Wednesday", "next Thursday", "next Friday", "next Saturday",
                "next Sunday",
            ]
        ),
        (
            NaturalDue.german,
            [
                "nächsten Montag", "nächsten Dienstag", "nächsten Mittwoch", "nächsten Donnerstag", "nächsten Freitag",
                "nächsten Samstag", "nächsten Sonntag",
            ]
        ),
        (
            NaturalDue.spanish,
            [
                "el próximo lunes", "el próximo martes", "el próximo miércoles", "el próximo jueves",
                "el próximo viernes", "el próximo sábado", "el próximo domingo",
            ]
        ),
        (
            NaturalDue.french,
            [
                "lundi prochain", "mardi prochain", "mercredi prochain", "jeudi prochain", "vendredi prochain",
                "samedi prochain", "dimanche prochain",
            ]
        ),
    ]

    private func replaced(_ text: String, _ table: NaturalDueTable, today: String = "2026-12-16") throws -> String {
        let today = try #require(TaskDate(today))
        let locale = Locale(identifier: table.language)
        guard let found = NaturalDue.find(in: text, today: today, locale: locale, table: table) else { return text }
        return text.replacingCharacters(in: found.range, with: "@\(found.date)")
    }

    @Test(arguments: days) func everyDayOfTheNextWeekInEveryLanguage(today: String, monday: String) throws {
        let start = try #require(TaskDate(monday))
        for (table, phrases) in Self.phrases {
            #expect(phrases.count == 7)
            for (offset, phrase) in phrases.enumerated() {
                let date = try #require(start.adding(days: offset))
                #expect(try replaced("Anna \(phrase) 9:00", table, today: today) == "Anna @\(date) 9:00")
            }
        }
    }

    /// Today is Wednesday 2026-12-16; the next Monday is the 21st and the next Friday the 25th.
    @Test(arguments: [
        ("Schůzka v příští pátek", "Schůzka @2026-12-25"), ("Presunout na pristi patek", "Presunout @2026-12-25"),
        ("Příští pátek schůzka", "@2026-12-25 schůzka"), ("Hotovo do příštího pondělí", "Hotovo do @2026-12-21"),
        ("Připravit k příštímu úterý", "Připravit k @2026-12-22"),
    ])
    func czechForms(text: String, expected: String) throws {
        #expect(try replaced(text, NaturalDue.czech) == expected)
    }

    @Test(arguments: [
        ("Meeting on next Friday", "Meeting @2026-12-25"), ("NEXT FRIDAY call Anna", "@2026-12-25 call Anna"),
        ("Call (next Friday)", "Call (@2026-12-25)"),
        ("Call Anna next Friday, then rest", "Call Anna @2026-12-25, then rest"),
    ])
    func englishForms(text: String, expected: String) throws {
        #expect(try replaced(text, NaturalDue.english) == expected)
    }

    @Test(arguments: [
        ("Treffen am nächsten Freitag", "Treffen @2026-12-25"), ("Treffen naechsten Freitag", "Treffen @2026-12-25"),
        ("Nächster Freitag: Treffen", "@2026-12-25: Treffen"), ("Neu ab nächstem Montag", "Neu ab @2026-12-21"),
        // "Der kommende Freitag" is the nearest one.
        ("Treffen kommenden Freitag", "Treffen kommenden @2026-12-18"),
    ])
    func germanForms(text: String, expected: String) throws {
        #expect(try replaced(text, NaturalDue.german) == expected)
    }

    @Test(arguments: [
        ("Reunión próximo viernes", "Reunión @2026-12-25"), ("Reunion el proximo viernes", "Reunion @2026-12-25"),
        ("Reunión el viernes próximo", "Reunión @2026-12-25"), ("Reunión el viernes que viene", "Reunión @2026-12-25"),
        ("Gimnasio de lunes a viernes próximo", "Gimnasio de lunes a viernes próximo"),
        ("Comprar velas para el próximo Viernes Santo", "Comprar velas para el próximo Viernes Santo"),
    ])
    func spanishForms(text: String, expected: String) throws {
        #expect(try replaced(text, NaturalDue.spanish) == expected)
    }

    @Test(arguments: [
        ("Réunion le vendredi prochain", "Réunion @2026-12-25"),
        ("Réunion le prochain vendredi", "Réunion @2026-12-25"),
        ("Réunion ce vendredi prochain", "Réunion @2026-12-25"),
        // As "la réunion du lundi": the day belongs to the meeting.
        ("Préparer la réunion du lundi prochain", "Préparer la réunion du lundi prochain"),
        ("Préparer la réunion du prochain lundi", "Préparer la réunion du prochain lundi"),
    ])
    func frenchForms(text: String, expected: String) throws {
        #expect(try replaced(text, NaturalDue.french) == expected)
    }

    /// The word for "next" counts only as a plain word right beside the day; else the day is the nearest one.
    @Test(arguments: [
        ("Call Friday", "Call @2026-12-18"), ("Call #next Friday", "Call #next @2026-12-18"),
        ("What is next? Friday", "What is next? @2026-12-18"), ("Read up-next Friday", "Read up-next @2026-12-18"),
        ("Report next week", "Report @2026-12-23"),
    ])
    func withoutNextTheDayIsTheNearestOne(text: String, expected: String) throws {
        #expect(try replaced(text, NaturalDue.english) == expected)
    }

    @Test func aDateBehindTheDayStillCounts() throws {
        #expect(try replaced("Meeting next Friday 1/15", NaturalDue.english) == "Meeting next Friday @2027-01-15")
        #expect(try replaced("Schůzka příští pátek 15. 1.", NaturalDue.czech) == "Schůzka příští pátek @2027-01-15")
        #expect(
            try replaced("Réunion vendredi prochain 15/01", NaturalDue.french)
                == "Réunion vendredi prochain @2027-01-15")
        for text in ["Meeting next Friday, January 15", "Meeting next Friday the 15th of January"] {
            #expect(try replaced(text, NaturalDue.english) == text)
        }
    }

    @Test func theTaskIsAddedWithoutTheWordForNext() throws {
        let today = try #require(TaskDate("2026-12-16"))
        let draft = QuickTaskDraft(text: "Call the office next Friday !! #work")
            .resolvingNaturalDue(today: today, locale: Locale(identifier: "en_US"))
        #expect(draft.text == "Call the office @2026-12-25 !! #work")
        #expect(draft.title == "Call the office")
    }
}
