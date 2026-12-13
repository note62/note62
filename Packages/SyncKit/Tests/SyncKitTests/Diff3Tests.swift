import Foundation
import Testing

@testable import SyncKit

@Suite struct Diff3Tests {
    private func merge(_ base: String, _ local: String, _ remote: String) -> String? {
        switch Diff3.merge(base: Data(base.utf8), local: Data(local.utf8), remote: Data(remote.utf8)) {
        case .merged(let data): return (String(bytes: data, encoding: .utf8) ?? "")
        case .conflict: return nil
        }
    }

    @Test func identicalSidesAndOneSidedChanges() {
        #expect(merge("a\nb\n", "a\nb\n", "a\nb\n") == "a\nb\n")
        #expect(merge("a\nb\n", "a\nX\n", "a\nb\n") == "a\nX\n")
        #expect(merge("a\nb\n", "a\nb\n", "a\nY\n") == "a\nY\n")
        #expect(merge("a\nb\n", "a\nX\n", "a\nX\n") == "a\nX\n")
    }

    /// A merged note keeps the BOM and the line endings of the sides (issue 252): lines are compared with their
    /// endings and nothing is rewritten.
    @Test func aMergeKeepsTheBOMAndCRLF() {
        let base = "\u{FEFF}1\r\n2\r\n3\r\n4\r\n5\r\n6\r\n"
        let local = "\u{FEFF}ONE\r\n2\r\n3\r\n4\r\n5\r\n6\r\n"
        let remote = "\u{FEFF}1\r\n2\r\n3\r\n4\r\n5\r\nSIX\r\n"
        // By bytes: decoding a `String` from data would drop the BOM.
        guard
            case .merged(let data) = Diff3.merge(
                base: Data(base.utf8), local: Data(local.utf8), remote: Data(remote.utf8))
        else {
            Issue.record("the sides change different lines and merge")
            return
        }
        #expect(Array(data) == Array("\u{FEFF}ONE\r\n2\r\n3\r\n4\r\n5\r\nSIX\r\n".utf8))
    }

    @Test func aMergeKeepsMixedEndingsLineByLine() {
        let merged = merge("a\r\nb\nc\r\nd\n", "a\r\nB\nc\r\nd\n", "a\r\nb\nc\r\nD\n")
        #expect(merged.map { Array($0.utf8) } == Array("a\r\nB\nc\r\nD\n".utf8))
    }

    @Test func distantChangesMerge() {
        let base = "1\n2\n3\n4\n5\n6\n"
        #expect(merge(base, "ONE\n2\n3\n4\n5\n6\n", "1\n2\n3\n4\n5\nSIX\n") == "ONE\n2\n3\n4\n5\nSIX\n")
    }

    @Test func insertionsInDifferentPlaces() {
        let base = "a\nb\nc\n"
        #expect(merge(base, "top\na\nb\nc\n", "a\nb\nc\nbottom\n") == "top\na\nb\nc\nbottom\n")
    }

    @Test func deletionAndEditElsewhere() {
        let base = "a\nb\nc\nd\ne\n"
        #expect(merge(base, "a\nc\nd\ne\n", "a\nb\nc\nd\nE\n") == "a\nc\nd\nE\n")
    }

    @Test func sameLineChangedDifferentlyConflicts() {
        #expect(merge("a\nb\nc\n", "a\nX\nc\n", "a\nY\nc\n") == nil)
    }

    @Test func insertionsAtSamePlaceConflict() {
        #expect(merge("a\nc\n", "a\nX\nc\n", "a\nY\nc\n") == nil)
    }

    @Test func deleteVersusEditConflicts() {
        #expect(merge("a\nb\nc\n", "a\nc\n", "a\nB\nc\n") == nil)
    }

    @Test func bothInsertTheSameLinesMerges() {
        #expect(merge("a\nc\n", "a\nX\nc\n", "a\nX\nc\n") == "a\nX\nc\n")
    }

    @Test func emptyBaseWithDifferentContentConflicts() {
        #expect(merge("", "mine\n", "theirs\n") == nil)
    }

    @Test func missingFinalNewlineIsKept() {
        #expect(merge("x\na\nb", "X\na\nb", "x\na\nB") == "X\na\nB")
    }

    @Test func byteExactForCanonicallyEquivalentText() {
        // "é" composed and decomposed are equal Swift Strings but different bytes: the merge must not mix them.
        let composed = "caf\u{E9}\n"
        let decomposed = "cafe\u{301}\n"
        let result = Diff3.merge(
            base: Data("x\n".utf8), local: Data(composed.utf8), remote: Data(decomposed.utf8))
        #expect(result == .conflict)
    }

    @Test func tooBigInputIsAConflictNotAGuess() {
        let base = (0..<3000).map { "base \($0)\n" }.joined()
        let local = (0..<3000).map { "local \($0)\n" }.joined()
        let remote = (0..<3000).map { "remote \($0)\n" }.joined()
        #expect(Diff3.merge(base: Data(base.utf8), local: Data(local.utf8), remote: Data(remote.utf8)) == .conflict)
    }

    @Test func randomNonOverlappingEditsAlwaysMerge() {
        var generator = SeededGenerator(seed: 7)
        for _ in 0..<200 {
            let lines = (0..<30).map { "line \($0)\n" }
            var local = lines
            var remote = lines
            // Local edits the first half, remote the second half; a line apart keeps the regions separate.
            for index in 0..<12 where Int.random(in: 0..<3, using: &generator) == 0 { local[index] = "L\(index)\n" }
            for index in 16..<30 where Int.random(in: 0..<3, using: &generator) == 0 { remote[index] = "R\(index)\n" }
            let expected = Array(local[0..<16]) + Array(remote[16..<30])
            #expect(merge(lines.joined(), local.joined(), remote.joined()) == expected.joined())
        }
    }
}

/// Deterministic generator (SplitMix64) for tests that must be reproducible from a seed.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
