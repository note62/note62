import Foundation
import PreviewKit
import Testing

@testable import SharedUI

@Suite struct PreviewRecurrenceLabelsTests {
    @Test func everyUnitHasTheWordsOfAnIntervalAndOfTheFormsOfThePlural() {
        let labels = PreviewRecurrenceLabels.labels()
        for unit in ["day", "week", "month", "year"] {
            #expect(labels["repeat.\(unit)"]?.isEmpty == false)
            // The number is filled in by the page: no number of the samples stays in the template.
            for form in ["zero", "one", "two", "few", "many", "other"] {
                let template = labels["repeat.\(unit).\(form)"] ?? ""
                #expect(template.contains("%d"), "\(unit).\(form): \(template)")
                let hasDigit = template.contains { $0.isNumber }
                #expect(!hasDigit, "\(unit).\(form): \(template)")
            }
        }
    }

    @Test func thePageGetsTheLanguageOfTheTextsForThePluralForms() {
        // The templates are in the language of the app, which the person can change: it is not the locale of the dates.
        let language = PreviewRecurrenceLabels.labels()["repeatLocale"] ?? ""
        #expect(!language.isEmpty && !language.contains("_"))
    }

    @Test func theDaysOfTheWeekAreNamedAndHaveTheFormatOfTheList() {
        let labels = PreviewRecurrenceLabels.labels()
        for day in ["mon", "tue", "wed", "thu", "fri", "sat", "sun"] {
            #expect(labels["repeat.weekday.\(day)"]?.isEmpty == false)
        }
        #expect(labels["repeat.weekdays"]?.contains("%@") == true)
    }

    @Test func thePageGetsThemWithItsOtherLabels() {
        let labels = PreviewEnvironment.hostLabels()
        #expect(labels["repeat.week"] != nil && labels["today"] != nil && labels["locale"] != nil)
        #expect(["h11", "h12", "h23", "h24"].contains(labels["hourCycle"] ?? ""))
    }
}
