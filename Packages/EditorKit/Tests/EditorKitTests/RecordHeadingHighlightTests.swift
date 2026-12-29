#if canImport(AppKit)
import AppKit
import Foundation
import Testing

@testable import EditorKit

@MainActor
@Suite struct RecordHeadingHighlightTests {
    private func words(_ storage: NSTextStorage) -> [String] {
        var found: [String] = []
        let all = NSRange(location: 0, length: storage.length)
        storage.enumerateAttribute(.editorRecordHeading, in: all) { value, range, _ in
            guard let word = value as? String else { return }
            found.append("\((storage.string as NSString).substring(with: range))=\(word)")
        }
        return found
    }

    @Test func onlyAHabitHasTheHeadingDrawnAsAWord() {
        let body = "## !record\n\n```\n## !record\n```\n"
        let (habit, _) = makeHighlighted("---\nhabit: 3\n---\n" + body)
        #expect(words(habit) == ["!record=Log"])
        #expect(habit.string == "---\nhabit: 3\n---\n" + body)
        let (plain, _) = makeHighlighted(body)
        #expect(words(plain).isEmpty)
    }

    @Test func theKeyComingAndGoingRepaintsTheHeading() {
        let (storage, controller) = makeHighlighted("---\ntags: a\n---\n## !record\n")
        #expect(words(storage).isEmpty)
        storage.replaceCharacters(in: NSRange(location: 4, length: 0), with: "habit: 1\n")
        controller.styleAllNow()
        #expect(words(storage) == ["!record=Log"])
        storage.replaceCharacters(in: NSRange(location: 4, length: 9), with: "")
        controller.styleAllNow()
        #expect(words(storage).isEmpty)
    }

    @Test func theWordShowsAsWrittenWhileTheCaretIsOnItsLine() {
        let chrome = EditorChrome(style: makeStyle())
        let line = NSRange(location: 10, length: 11)
        for (location, revealed) in [(0, false), (9, false), (10, true), (20, true), (21, false)] {
            chrome.selection = NSRange(location: location, length: 0)
            #expect(chrome.isLineRevealed(line, endsWithNewline: true) == revealed)
        }
        chrome.selection = NSRange(location: 21, length: 0)
        #expect(chrome.isLineRevealed(line, endsWithNewline: false))
        chrome.selection = NSRange(location: 0, length: 12)
        #expect(chrome.isLineRevealed(line, endsWithNewline: true))
    }
}
#endif
