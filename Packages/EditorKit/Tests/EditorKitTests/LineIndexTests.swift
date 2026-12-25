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

    /// The UTF-16 offsets at which a text can be cut without splitting a surrogate pair (every edit of a text view
    /// is aligned like this; a lone surrogate cannot be kept by a Swift `String`, so the text of the test could
    /// not be built from one on every platform).
    private func cutPoints(_ text: String) -> [Int] {
        var points = [0]
        var offset = 0
        for scalar in text.unicodeScalars {
            offset += scalar.value > 0xFFFF ? 2 : 1
            points.append(offset)
        }
        return points
    }

    @Test func editsGiveTheSameIndexAsBuildingItAgain() {
        var text = "alpha\nbeta\ngamma\n\ndelta"
        var index = LineIndex(text as NSString)
        var generator = SystemRandomNumberGenerator()
        let pieces = ["", "x", "\n", "ab\ncd", "\n\n", "line\n", "é\n😀", "\r\n"]
        for _ in 0..<500 {
            let points = cutPoints(text)
            let first = Int.random(in: 0..<points.count, using: &generator)
            let last = min(points.count - 1, first + Int.random(in: 0...6, using: &generator))
            let range = NSRange(location: points[first], length: points[last] - points[first])
            let replacement = pieces.randomElement(using: &generator)!
            let units = Array(text.utf16)
            let edited =
                units[..<range.location] + Array(replacement.utf16) + units[(range.location + range.length)...]
            text = String(decoding: edited, as: UTF16.self)
            index.replace(range, with: replacement as NSString)
            #expect(index.length == text.utf16.count)
            #expect(index == LineIndex(text as NSString))
        }
    }

    /// An edit must not cost like building the index again. Both are measured in the same run, so a slow or busy
    /// machine stretches both, and the fastest of a few rounds counts, so one pause does not. Forty edits may take as
    /// long as four builds (an edit at most a tenth of a build); with a build in every edit they take forty.
    @Test func aLargeFileIsIndexedAndEditedQuickly() {
        let text = String(repeating: "a line of the note\n", count: 500_000) as NSString
        var index = LineIndex(text)
        #expect(index.count == 500_001)
        let clock = ContinuousClock()
        var builds: [Duration] = []
        var edits: [Duration] = []
        for round in 0..<3 {
            var built = LineIndex()
            builds.append(clock.measure { built = LineIndex(text) })
            #expect(built.count == 500_001)
            edits.append(
                clock.measure {
                    for step in round * 40..<(round + 1) * 40 {
                        index.replace(NSRange(location: 1_000_000 + step, length: 0), with: "\n")
                    }
                })
        }
        print("LineIndex, 500 000 lines: build \(builds), 40 edits \(edits)")
        #expect(edits.min()! < builds.min()! * 4)
        #expect(index.count == 500_121)
    }
}
