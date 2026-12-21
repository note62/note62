import Foundation
import TasksKit
import Testing

@testable import EditorKit

@Suite struct RecurrenceLabelTests {
    private func bundle(_ language: String) throws -> Bundle {
        let path = try #require(Bundle.module.path(forResource: language, ofType: "lproj"))
        return try #require(Bundle(path: path))
    }

    // Plural forms come from `.stringsdict`, which Foundation reads on Apple platforms only.
    #if canImport(Darwin)
    @Test func englishLabels() throws {
        let en = try bundle("en")
        #expect(RecurrenceLabel.text(for: .interval(count: 1, unit: .week), bundle: en) == "Every week")
        #expect(
            RecurrenceLabel.text(for: .interval(count: 2, unit: .month), bundle: en, language: "en") == "Every 2 months"
        )
        #expect(RecurrenceLabel.text(for: .weekdays([.mon, .thu]), bundle: en) == "Every week: Mon, Thu")
    }

    @Test func czechLabelsUseTheRightPluralForm() throws {
        let cs = try bundle("cs")
        #expect(RecurrenceLabel.text(for: .interval(count: 1, unit: .day), bundle: cs) == "Každý den")
        let two = RecurrenceLabel.text(for: .interval(count: 2, unit: .week), bundle: cs, language: "cs")
        #expect(two == "Každé 2 týdny", "got \(two)")
        #expect(
            RecurrenceLabel.text(for: .interval(count: 5, unit: .week), bundle: cs, language: "cs") == "Každých 5 týdnů"
        )
        #expect(RecurrenceLabel.text(for: .weekdays([.mon, .thu]), bundle: cs) == "Každý týden: po, čt")
    }

    private func label(_ token: String, _ language: String) throws -> String {
        let recurrence = try #require(TaskItem.parse(line: "- [ ] a " + token)?.recurrence)
        return RecurrenceLabel.text(for: recurrence, bundle: try bundle(language), language: language)
    }

    @Test func englishLabelsOfTheNewerForms() throws {
        #expect(try label("every 2 weeks on mon,thu", "en") == "Every 2 weeks on Mon, Thu")
        #expect(
            try label("every 2 weeks on mon,thu until 2027-06-30", "en")
                == "Every 2 weeks on Mon, Thu, until Jun 30, 2027")
        #expect(try label("every 3 months after done", "en") == "Every 3 months after completion")
        #expect(try label("every weekday 10x", "en") == "Every weekday, 10 times left")
        #expect(try label("every week after done 1x", "en") == "Every week after completion, 1 time left")
    }

    @Test func czechLabelsOfTheNewerForms() throws {
        #expect(try label("every 2 weeks on mon,thu", "cs") == "Každé 2 týdny: po, čt")
        // the date in the format of the language (the separators differ between systems)
        let until = try label("every week until 2027-06-30", "cs")
        #expect(until.hasPrefix("Každý týden, do 30.") && until.hasSuffix("2027"), "got \(until)")
        #expect(try label("every 3 months after done", "cs") == "Každé 3 měsíce po dokončení")
        #expect(try label("every weekday 10x", "cs") == "Každý pracovní den, zbývá 10 opakování")
        #expect(try label("every weekday 3x", "cs") == "Každý pracovní den, zbývají 3 opakování")
    }

    #endif

    @Test func theTokenInTheFileIsNotTranslated() {
        #expect(TaskRecurrence.interval(count: 2, unit: .week).token == "every 2 weeks")
    }
}
