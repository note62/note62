import Foundation
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Platform-independent checks of the highlight engine and list continuation, run from both `--selftest`s.
enum EngineChecks {
    static func run(_ report: (String, Bool, String) -> Void) {
        func check(_ n: String, _ ok: Bool, _ d: String = "") { report(n, ok, d) }
        // EOF line start must not be duplicated (review finding)
        let storage = NSTextStorage()
        let e = HighlightEngine(storage: storage)
        e.load("a\n")
        e.highlightAllNow()
        check("engine: initial starts of 'a\\n' are [0, 2]", e.starts == [0, 2], "\(e.starts)")
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "x")
        check("engine: inserting x at 0 gives [0, 3]", e.starts == [0, 3], "\(e.starts)")
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "y")
        check("engine: repeating does not grow the line table", e.starts == [0, 4], "\(e.starts)")
        storage.replaceCharacters(in: NSRange(location: 4, length: 0), with: "z")
        check("engine: typing on the empty last line", e.starts == [0, 4] && e.lineStartsAreConsistent(), "\(e.starts)")

        // random edits keep the line table identical to a full rescan
        e.load("# t\n- [ ] a @2026-12-11\n```\ncode\n```\n")
        e.highlightAllNow()
        var seed: UInt64 = 7
        let alphabet = Array("ab\n\n`- #@ ")
        var ok = true
        for _ in 0..<400 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let len = storage.length
            let loc = Int((seed >> 33) % UInt64(len + 1))
            let del = (seed >> 20) % 3 == 0 && loc < len ? 1 : 0
            let ch = String(alphabet[Int((seed >> 40) % UInt64(alphabet.count))])
            storage.replaceCharacters(in: NSRange(location: loc, length: del), with: del == 1 ? "" : ch)
            if !e.lineStartsAreConsistent() { ok = false; break }
        }
        check("engine: line table stays consistent over 400 random edits", ok)

        // huge list numbers must not trap (Int overflow) and are not list markers
        let big = "9223372036854775807. item"
        check("Enter after '9223372036854775807. item' is a plain newline", ListContinuation.edit(for: big as NSString, caret: big.utf16.count) == nil)
        let nine = "999999999. item"
        check("9-digit number continues with 1000000000.", ListContinuation.edit(for: nine as NSString, caret: nine.utf16.count)?.text == "\n1000000000. ")
        let ten = "1234567890. item"
        check("10-digit number is not a list", ListContinuation.edit(for: ten as NSString, caret: ten.utf16.count) == nil)

        // list continuation is off inside code blocks and frontmatter
        let text = "```\n- item\n```\n- real\n"
        e.load(text)
        e.highlightAllNow()
        let inCode = (text as NSString).range(of: "- item").location + 6
        check("engine: line inside fence has state .fence", e.blockState(at: inCode) == .fence)
        check("Enter inside a code block is a plain newline",
              ListContinuation.edit(for: text as NSString, caret: inCode, blockState: e.blockState(at: inCode)) == nil)
        let real = (text as NSString).range(of: "- real").location + 6
        check("Enter after a real list item continues", ListContinuation.edit(for: text as NSString, caret: real, blockState: e.blockState(at: real)) != nil)
    }
}
