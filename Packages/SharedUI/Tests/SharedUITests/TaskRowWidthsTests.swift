import Testing

@testable import SharedUI

@Suite struct TaskRowWidthsTests {
    private typealias Share = (text: Double, link: Double)

    private func widths(_ available: Double, text: Double = 300, link: Double = 200, minimum: Double = 80) -> Share {
        let result = TaskRowWidths.widths(
            available: available, textIdeal: text, linkIdeal: link, linkMinimum: minimum)
        return (Double(result.text), Double(result.link))
    }

    @Test func aShortTextLeavesTheLinkWholeAndTheTextTakesTheRest() {
        let result = widths(900, text: 100)
        #expect(result.link == 200)
        #expect(result.text == 700)
    }

    @Test func theFolderIsCutBeforeTheText() {
        let result = widths(450)
        #expect(result.text == 300)
        #expect(result.link == 150)
    }

    @Test func theLinkNeverGoesBelowItsMinimum() {
        let result = widths(300)
        #expect(result.link == 80)
        #expect(result.text == 220)
    }

    @Test func aMinimumAboveTheIdealIsTheIdeal() {
        let result = widths(500, link: 50, minimum: 80)
        #expect(result.link == 50)
    }

    @Test func aNarrowRowKeepsNothingNegative() {
        let result = widths(40)
        #expect(result.text == 0)
        #expect(result.link == 80)
    }
}
