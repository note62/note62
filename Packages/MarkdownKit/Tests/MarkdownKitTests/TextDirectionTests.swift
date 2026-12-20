import Foundation
import Testing

@testable import MarkdownKit

/// The direction of a paragraph, against the same fixtures the preview is tested with (`Web/test/direction.test.js`):
/// the editor and the preview must agree on which side a paragraph starts.
@Suite struct TextDirectionTests {
    struct Case: Decodable, Sendable, CustomTestStringConvertible {
        var name: String
        var text: String
        var direction: String?
        var testDescription: String { name }
    }

    struct Fixtures: Decodable {
        var cases: [Case]
    }

    static let cases: [Case] = {
        // Packages/MarkdownKit/Tests/MarkdownKitTests/<this file>: five levels up is the repository
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let file = url.appendingPathComponent("Web/test/fixtures/text-direction.json")
        guard let data = try? Data(contentsOf: file),
            let fixtures = try? JSONDecoder().decode(Fixtures.self, from: data)
        else { return [] }
        return fixtures.cases
    }()

    @Test func thereAreFixtures() {
        #expect(Self.cases.count >= 20)
    }

    @Test(arguments: cases)
    func paragraphHasTheDirectionOfTheFixture(_ testCase: Case) {
        #expect(TextDirection.of(testCase.text)?.rawValue == testCase.direction)
    }

    @Test func talliesOfParagraphsAddUp() {
        var block = TextDirection.Tally("Hello world")
        #expect(block.direction == .leftToRight)
        block.add(TextDirection.Tally("مرحبا بكم في التطبيق"))
        #expect(block.rightToLeftWords == 4)
        #expect(block.leftToRightWords == 2)
        #expect(block.direction == .rightToLeft)
        // the first letter of the block decides a tie, whichever paragraph it is in
        var tie = TextDirection.Tally("12")
        tie.add(TextDirection.Tally("שלום"))
        tie.add(TextDirection.Tally("Hello"))
        #expect(tie.direction == .rightToLeft)
    }

    /// Czech and English notes stay left to right whatever they hold: no letter of theirs counts as right to left.
    @Test func latinGreekAndCyrillicLettersAreLeftToRight() {
        let text = "ÁáČčĎďÉéĚěÍíŇňÓóŘřŠšŤťÚúŮůÝýŽž ßäöü ÆØÅ ĳœ ΑαΩω АаЯя"
        let tally = TextDirection.Tally(text)
        #expect(tally.rightToLeftWords == 0)
        #expect(tally.direction == .leftToRight)
        #expect(!TextDirection.hasRightToLeftLetter(text))
    }

    @Test func aRightToLeftLetterAnywhereIsFound() {
        #expect(TextDirection.hasRightToLeftLetter("Hello שלום"))
        #expect(TextDirection.hasRightToLeftLetter("iPhoneهو"))
        // Arabic-Indic digits and a Hebrew point alone are not letters
        #expect(!TextDirection.hasRightToLeftLetter("١٢٣ \u{05B0} 123"))
        #expect(!TextDirection.hasRightToLeftLetter(""))
    }
}
