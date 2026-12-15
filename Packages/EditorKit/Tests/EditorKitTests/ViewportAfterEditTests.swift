#if canImport(AppKit)
import AppKit
import Foundation
import Testing
import ThemeKit

@testable import EditorKit

/// After an edit in a long note the visible area behind the edit must have laid out fragments again (the text
/// must not vanish until the caret moves).
@MainActor @Suite(.serialized) struct ViewportAfterEditTests {
    private static let paragraph = "Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor."

    /// About 15 000 characters: short and wrapped lines, some with chips.
    private static var note: String {
        (0..<310).map { index in
            switch index % 5 {
            case 0: return "## Heading \(index)"
            case 1: return "- [ ] task \(index) @2026-12-\(10 + index % 18) #tag\(index)"
            case 2: return paragraph + " [[missing \(index)]] and [[ok]]"
            case 3: return ""
            default: return "line \(index) " + paragraph
            }
        }.joined(separator: "\n")
    }

    private func makeController(_ text: String, windows: inout [NSWindow]) -> EditorController {
        let session = EditorSession(text: text, clock: ManualClock())
        var configuration = EditorConfiguration()
        configuration.showsLineNumbers = true
        session.linkStateProvider = { $0.target.hasPrefix("missing") ? .unresolved : .resolved }
        let controller = EditorController(session: session, configuration: configuration, appearance: .light)
        controller.core.highlight.styleAllNow()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 600), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.contentView = controller.scrollView
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 520, height: 600)
        window.makeFirstResponder(controller.textView)
        windows.append(window)
        controller.scrollView.layoutSubtreeIfNeeded()
        return controller
    }

    /// Scrolls so that `offset` is near the top of the window.
    private func scroll(_ controller: EditorController, toOffset offset: Int) {
        let manager = controller.textView.textLayoutManager!
        let content = manager.textContentManager!
        let location = content.location(content.documentRange.location, offsetBy: offset)!
        manager.ensureLayout(for: NSTextRange(location: location))
        let fragment = manager.textLayoutFragment(for: location)!
        let clip = controller.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: fragment.layoutFragmentFrame.minY))
        controller.scrollView.reflectScrolledClipView(clip)
        controller.scrollView.layoutSubtreeIfNeeded()
    }

    /// What is wrong with the layout of the visible area: empty when the fragments cover it without a gap.
    private func problems(_ controller: EditorController) -> [String] {
        let textView = controller.textView
        let manager = textView.textLayoutManager!
        let content = manager.textContentManager!
        var found: [String] = []
        let visible = textView.visibleRect
        let origin = textView.textContainerOrigin
        guard let viewport = manager.textViewportLayoutController.viewportRange else { return ["no viewport range"] }
        // The viewport must reach the end of the visible area (or the end of the text).
        var covered = visible.minY - origin.y
        var count = 0
        manager.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            let frame = fragment.layoutFragmentFrame
            if fragment.state != .layoutAvailable { found.append("fragment \(count) not laid out") }
            if frame.minY > covered + 1 && frame.minY > visible.minY - origin.y {
                found.append("gap before y=\(frame.minY), covered to \(covered)")
            }
            covered = max(covered, frame.maxY)
            count += 1
            return frame.minY < visible.maxY - origin.y
        }
        let atEnd = manager.offset(from: viewport.endLocation, to: content.documentRange.endLocation) == 0
        if covered < visible.maxY - origin.y && !atEnd {
            found.append("viewport ends at \(covered), visible to \(visible.maxY)")
        }
        return found
    }

    private func settle(_ controller: EditorController) {
        controller.scrollView.layoutSubtreeIfNeeded()
        controller.textView.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        controller.scrollView.layoutSubtreeIfNeeded()
    }

    /// Pumps the run loop until the layout stops changing (the same number of laid out fragments and the same
    /// height twice in a row): how soon the system finishes a layout depends on the load of the machine.
    private func settleFully(_ controller: EditorController) {
        var previousCount = -1
        var previousHeight: CGFloat = -1
        var stable = 0
        for _ in 0..<100 {
            settle(controller)
            let count = laidOutFragments(controller)
            let height = controller.textView.frame.height
            stable = count == previousCount && height == previousHeight ? stable + 1 : 0
            previousCount = count
            previousHeight = height
            if stable >= 2 { return }
        }
    }

    /// How many fragments of the whole text are laid out right now (nothing is laid out by asking).
    private func laidOutFragments(_ controller: EditorController) -> Int {
        let manager = controller.textView.textLayoutManager!
        var count = 0
        manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: []) { fragment in
            if fragment.state == .layoutAvailable { count += 1 }
            return true
        }
        return count
    }

    /// A note scrolled to the middle with the caret `offset` characters behind the top of the visible area.
    private func scrolledNote(_ windows: inout [NSWindow], caretBehindTop offset: Int = 200) async -> EditorController {
        let controller = makeController(Self.note, windows: &windows)
        // The opened note is decorated (the underlines of its broken links) before anything else happens; when
        // that lands is up to the load of the machine, so it is done here and waited for.
        controller.scheduleLinkDecoration()
        await controller.decorationTask?.value
        let length = (controller.textView.string as NSString).length
        #expect(length > 12_000)
        scroll(controller, toOffset: length / 2)
        settle(controller)
        #expect(problems(controller).isEmpty, "\(problems(controller))")
        let manager = controller.textView.textLayoutManager!
        let top = manager.offset(
            from: manager.documentRange.location, to: manager.textViewportLayoutController.viewportRange!.location)
        controller.textView.setSelectedRange(NSRange(location: top + offset, length: 0))
        return controller
    }

    /// Waits for the decoration of the links (it runs a moment after an edit) and the layout that follows.
    private func waitForDecoration() async throws {
        try await Task.sleep(for: .milliseconds(450))
    }

    @Test func deletingInTheMiddleKeepsTheTextBehindTheEdit() async throws {
        var windows: [NSWindow] = []
        let controller = await scrolledNote(&windows)
        for _ in 0..<80 {
            controller.textView.deleteBackward(nil)
            settle(controller)
            let issues = problems(controller)
            #expect(issues.isEmpty, "\(issues)")
            if !issues.isEmpty { break }
        }
        try await waitForDecoration()
        #expect(problems(controller).isEmpty, "\(problems(controller))")
    }

    @Test func theDecorationOfLinksDoesNotLayOutTheWholeNoteAgain() async throws {
        var windows: [NSWindow] = []
        let controller = await scrolledNote(&windows)
        try await waitForDecoration()  // the underlines of the broken links of the opened note
        let editedLengths = AttributeEdits()
        let observer = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: controller.textView.textStorage, queue: nil
        ) { note in
            guard let storage = note.object as? NSTextStorage, storage.editedMask.contains(.editedAttributes),
                !storage.editedMask.contains(.editedCharacters)
            else { return }
            let length = storage.editedRange.length
            MainActor.assumeIsolated { editedLengths.lengths.append(length) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        controller.textView.deleteBackward(nil)
        settleFully(controller)
        let laidOut = laidOutFragments(controller)
        let height = controller.textView.frame.height
        try await waitForDecoration()
        settle(controller)
        // Only the paragraphs of the edit are laid out again: the rest keeps its layout and the note its height.
        #expect(editedLengths.lengths.allSatisfy { $0 < 2_000 }, "\(editedLengths.lengths)")
        #expect(laidOutFragments(controller) >= laidOut)
        #expect(abs(controller.textView.frame.height - height) < 1, "\(height) -> \(controller.textView.frame.height)")
        #expect(problems(controller).isEmpty, "\(problems(controller))")
    }

    @Test func insertingKeepsTheTextBehindTheEdit() async throws {
        var windows: [NSWindow] = []
        let controller = await scrolledNote(&windows)
        controller.textView.insertText(
            String(repeating: "inserted text that wraps over several lines ", count: 30),
            replacementRange: NSRange(location: NSNotFound, length: 0))
        settle(controller)
        #expect(problems(controller).isEmpty, "\(problems(controller))")
        try await waitForDecoration()
        #expect(problems(controller).isEmpty, "\(problems(controller))")
    }

    @Test func deletingASelectionOverSeveralLinesAndUndoKeepTheText() async throws {
        var windows: [NSWindow] = []
        let controller = await scrolledNote(&windows)
        let start = controller.textView.selectedRange().location
        let original = controller.textView.string
        controller.textView.setSelectedRange(NSRange(location: start, length: 1_200))
        controller.textView.deleteBackward(nil)
        settle(controller)
        #expect(problems(controller).isEmpty, "\(problems(controller))")
        try await waitForDecoration()
        #expect(problems(controller).isEmpty, "\(problems(controller))")
        controller.textView.undoManager?.undo()
        settle(controller)
        #expect(controller.textView.string == original)
        #expect(problems(controller).isEmpty, "\(problems(controller))")
        try await waitForDecoration()
        #expect(problems(controller).isEmpty, "\(problems(controller))")
    }

    @Test func theUnderlineChangesCoverExactlyTheWantedRanges() {
        let storage = NSTextStorage(string: "aaaa bbbb cccc dddd")
        let dashed: [NSAttributedString.Key: Any] = [.underlineStyle: 1]
        storage.addAttributes(dashed, range: NSRange(location: 0, length: 9))  // aaaa bbbb
        storage.addAttributes(dashed, range: NSRange(location: 15, length: 4))  // dddd
        let wanted = [NSRange(location: 5, length: 4), NSRange(location: 10, length: 4)]  // bbbb, cccc
        let changes = EditorController.underlineChanges(in: storage, wanted: wanted)
        #expect(changes.remove == [NSRange(location: 0, length: 5), NSRange(location: 15, length: 4)])
        #expect(changes.add == [NSRange(location: 10, length: 4)])
        // Nothing to do when the text already has the underlines of the wanted links.
        let settled = NSTextStorage(string: "aaaa bbbb")
        settled.addAttributes(dashed, range: NSRange(location: 5, length: 4))
        let none = EditorController.underlineChanges(in: settled, wanted: [NSRange(location: 5, length: 4)])
        #expect(none.remove.isEmpty && none.add.isEmpty)
    }
}

@MainActor private final class AttributeEdits {
    var lengths: [Int] = []
}
#endif
