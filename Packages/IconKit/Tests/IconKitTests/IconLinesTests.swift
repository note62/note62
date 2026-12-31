import Testing

@testable import IconKit

@Suite struct IconLinesTests {
    @Test func theStandardLineIsTheOneOfLucideAtEverySize() {
        for side in [9.0, 12, 16, 24, 44] { #expect(IconLines.standard.width(side: side) == 2) }
    }

    @Test func thinIsNeverThickerAndBoldNeverThinnerThanTheStandard() {
        for side in stride(from: 1.0, through: 60, by: 0.5) {
            #expect(IconLines.thin.width(side: side) <= 2)
            #expect(IconLines.thin.width(side: side) >= 1.5)
            #expect(IconLines.bold.width(side: side) > 2)
        }
        #expect(IconLines.thin.width(side: 16) < 2)
    }

    /// The smallest icons of the app have 9 points: their thin lines are the standard ones.
    @Test func smallThinIconsKeepALegibleLine() {
        #expect(IconLines.thin.width(side: 9) == 2)
        #expect(IconLines.thin.width(side: 10) * 10 / IconLines.grid >= 0.75)
    }

    @Test func increasedContrastNeverMakesLinesThinner() {
        #expect(IconLines.thin.legible(increasedContrast: true) == .standard)
        #expect(IconLines.bold.legible(increasedContrast: true) == .bold)
        for lines in IconLines.allCases { #expect(lines.legible(increasedContrast: false) == lines) }
    }
}
