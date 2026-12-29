import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The names of journal entries in a list: from the name of the file, nothing of the note is read.
@Suite struct JournalTextTests {
    private func title(_ file: String, _ locale: String = "en_US") throws -> String {
        let name = try #require(JournalEntryName(fileName: file))
        return JournalText.title(of: JournalEntry(path: "Trip/" + file, name: name), locale: Locale(identifier: locale))
    }

    @Test func anEntryIsNamedByItsDay() throws {
        #expect(try title("2026-12-29.md") == "Tuesday, December 29, 2026")
        #expect(try title("2026-12-29.md.n62lock") == "Tuesday, December 29, 2026")
        #expect(try title("2026-12-29.md", "cs_CZ").contains("29. prosince 2026"))
    }

    @Test func furtherEntriesOfADayHaveTheirNumberOrTitle() throws {
        #expect(try title("2026-12-29 2.md") == "Tuesday, December 29, 2026 (2)")
        #expect(try title("2026-12-29 Harbor.md") == "Tuesday, December 29, 2026 – Harbor")
        #expect(try title("2026-12-29 Harbor.md.n62lock") == "Tuesday, December 29, 2026 – Harbor")
        #expect(try title("2026-12-29 .md") == "Tuesday, December 29, 2026")
    }

    @Test func theMonthOfTheTimelineHasTheYearOnlyWhenItIsAnotherOne() throws {
        let today = try #require(JournalDate(year: 2026, month: 12, day: 29))
        let earlier = try #require(JournalDate(year: 2025, month: 1, day: 1))
        let locale = Locale(identifier: "en_US")
        #expect(JournalText.month(today, today: today, locale: locale) == "Dec")
        #expect(JournalText.month(earlier, today: today, locale: locale) == "Jan 2025")
        #expect(JournalText.month(earlier, today: nil, locale: locale) == "Jan 2025")
        #expect(JournalText.month(earlier, today: today, locale: Locale(identifier: "cs_CZ")) == "led 2025")
        #expect(JournalText.day(today, today: today, locale: locale) == "Tuesday, December 29")
        #expect(JournalText.day(earlier, today: today, locale: locale) == "Wednesday, January 1, 2025")
    }

    /// The calendar and the time zone of the device do not move the day.
    @Test func theDayIsTheOneOfTheName() throws {
        #expect(try title("2024-02-29.md", "en_US@calendar=buddhist") == "Thursday, February 29, 2024")
        #expect(try title("2026-01-01.md") == "Thursday, January 1, 2026")
    }
}
