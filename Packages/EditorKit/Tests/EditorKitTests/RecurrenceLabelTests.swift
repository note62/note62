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

    #endif

    @Test func theTokenInTheFileIsNotTranslated() {
        #expect(TaskRecurrence.interval(count: 2, unit: .week).token == "every 2 weeks")
    }
}
