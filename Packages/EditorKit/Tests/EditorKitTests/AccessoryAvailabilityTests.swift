#if canImport(AppKit)
import AppKit
import Foundation
import Testing

@testable import EditorKit

/// What the buttons above the keyboard ask the editor while they only decide whether to be greyed out.
@MainActor @Suite struct AccessoryAvailabilityTests {
    private final class Counter { var reads = 0 }

    private func makeCore(_ text: String) -> EditorCore {
        let session = EditorSession(text: text, clock: ManualClock())
        return EditorCore(
            storage: NSTextStorage(), session: session, configuration: EditorConfiguration(), appearance: .light)
    }

    @Test func availabilityNeverReadsThePasteboard() {
        let core = makeCore("a note")
        core.highlight.load("a note")
        let counter = Counter()
        core.clipboardURL = {
            counter.reads += 1
            return "https://example.com"
        }
        let selection = NSRange(location: 0, length: 1)
        for action in AccessoryAction.allCases {
            guard let command = action.command else { continue }
            _ = core.isAvailable(command, selection: selection)
        }
        #expect(counter.reads == 0)
        #expect(core.isAvailable(.link, selection: selection))
    }

    @Test func availabilityDoesNotForcePendingTokenization() {
        let lines = (0..<3000).map { "line \($0)" }.joined(separator: "\n")
        let core = makeCore(lines)
        core.highlight.load(lines)
        core.highlight.styleAllNow()
        // An opening fence at the top changes the context of everything below it; the tokenizer scans a
        // budget of lines and leaves the rest to the slices.
        core.highlight.storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "````\n")
        #expect(core.highlight.syntax.needsRecompute)
        for command in [EditorCommand.insertTask, .insertCodeBlock, .outdent] {
            _ = core.isAvailable(command, selection: NSRange(location: 0, length: 0))
        }
        #expect(core.highlight.syntax.needsRecompute)
    }

    @Test func availabilityFollowsTheContextOnceSettled() {
        let text = "```\ncode\n```\ntext"
        let core = makeCore(text)
        core.highlight.load(text)
        core.highlight.styleAllNow()
        let inCode = NSRange(location: 5, length: 0)
        let inText = NSRange(location: (text as NSString).length, length: 0)
        #expect(!core.isAvailable(.insertTask, selection: inCode))
        #expect(core.isAvailable(.insertTask, selection: inText))
    }
}
#endif
