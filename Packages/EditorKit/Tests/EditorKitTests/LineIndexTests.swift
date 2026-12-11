import Foundation
import Testing

@testable import EditorKit

@Suite struct LineIndexTests {
    @Test func countsLogicalLines() {
        let index = LineIndex("one\ntwo\n\nfour" as NSString)
        #expect(index.count == 4)
        #expect(index.line(at: 0) == 0)
        #expect(index.line(at: 3) == 0)
        #expect(index.line(at: 4) == 1)
        #expect(index.line(at: 8) == 2)
        #expect(index.line(at: 9) == 3)
        #expect(index.line(at: 1000) == 3)
    }

    @Test func aTrailingNewlineStartsAnEmptyLine() {
        let index = LineIndex("a\n" as NSString)
        #expect(index.count == 2)
        #expect(index.line(at: 2) == 1)
        #expect(LineIndex("" as NSString).count == 1)
    }

    @Test func aLongLineIsOneLine() {
        let index = LineIndex(String(repeating: "word ", count: 10_000) as NSString)
        #expect(index.count == 1)
    }

    @Test func editsGiveTheSameIndexAsBuildingItAgain() {
        var text = "alpha\nbeta\ngamma\n\ndelta" as NSString
        var index = LineIndex(text)
        var generator = SystemRandomNumberGenerator()
        let pieces = ["", "x", "\n", "ab\ncd", "\n\n", "line\n", "é\n😀"]
        for _ in 0..<500 {
            let location = Int.random(in: 0...text.length, using: &generator)
            let length = Int.random(in: 0...min(6, text.length - location), using: &generator)
            let replacement = pieces.randomElement(using: &generator)! as NSString
            let range = NSRange(location: location, length: length)
            text = text.replacingCharacters(in: range, with: replacement as String) as NSString
            index.replace(range, with: replacement)
            #expect(index == LineIndex(text))
        }
    }

    @Test func aLargeFileIsIndexedAndEditedQuickly() {
        let text = String(repeating: "a line of the note\n", count: 500_000) as NSString
        var index = LineIndex(text)
        #expect(index.count == 500_001)
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for step in 0..<200 { index.replace(NSRange(location: 1_000_000 + step, length: 0), with: "\n") }
        }
        #expect(elapsed < .seconds(1))
        #expect(index.count == 500_201)
    }
}
