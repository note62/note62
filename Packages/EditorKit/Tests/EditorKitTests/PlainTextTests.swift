#if canImport(AppKit)
import AppKit
import Foundation
import Testing
import ThemeKit

@testable import EditorKit

/// The editor of a file that is not Markdown (a diagram source): the text is shown as it is.
@MainActor @Suite struct PlainTextTests {
    private let sample = "---\ntitle: T\n---\n# Heading\n**bold** `code` #tag @2026-12-11 [[Link]]\n- [ ] task\n"

    private func plainConfiguration() -> EditorConfiguration {
        var configuration = EditorConfiguration()
        configuration.isPlainText = true
        return configuration
    }

    private func makePlain(_ text: String) -> (EditorController, EditorSession) {
        let session = EditorSession(text: text, clock: ManualClock())
        let controller = EditorController(session: session, configuration: plainConfiguration(), appearance: .light)
        return (controller, session)
    }

    @Test func tabInADataFileTypesSpacesAndInOtherPlainTextItDoesNothing() {
        var data = plainConfiguration()
        data.codeLanguage = .yaml
        let core = EditorCore(
            storage: NSTextStorage(string: "a:\n"), session: EditorSession(text: "a:\n", clock: ManualClock()),
            configuration: data, appearance: .light)
        let edit = core.edit(for: .indent, selection: NSRange(location: 3, length: 0))
        #expect(
            edit
                == TextEdit(
                    range: NSRange(location: 3, length: 0), replacement: "  ",
                    selection: NSRange(location: 5, length: 0)))
        #expect(core.edit(for: .newline, selection: NSRange(location: 3, length: 0)) == nil)
        let diagram = EditorCore(
            storage: NSTextStorage(string: "a\n"), session: EditorSession(text: "a\n", clock: ManualClock()),
            configuration: plainConfiguration(), appearance: .light)
        #expect(diagram.edit(for: .indent, selection: NSRange(location: 1, length: 0)) == nil)
    }

    @Test func theHighlighterLeavesPlainTextInTheBaseStyle() {
        let storage = NSTextStorage()
        let controller = HighlightController(storage: storage, style: makeStyle())
        controller.isPlainText = true
        controller.load(sample)
        controller.styleAllNow()
        #expect(controller.isFullyStyled)
        let reference = NSTextStorage(string: sample, attributes: makeStyle().baseAttributes)
        #expect(firstDifference(storage, reference) == nil)
        #expect(controller.lineKind(at: 0) == .plain)
    }

    @Test func markdownIsStyledWhenTheFlagIsOff() {
        let (storage, _) = makeHighlighted(sample)
        let reference = NSTextStorage(string: sample, attributes: makeStyle().baseAttributes)
        #expect(firstDifference(storage, reference) != nil)
    }

    @Test func editingPlainTextKeepsTheBaseStyle() {
        let storage = NSTextStorage()
        let controller = HighlightController(storage: storage, style: makeStyle())
        controller.isPlainText = true
        controller.load("graph TD\n")
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "# **x**\n")
        #expect(controller.isFullyStyled)
        let reference = NSTextStorage(string: storage.string, attributes: makeStyle().baseAttributes)
        #expect(firstDifference(storage, reference) == nil)
    }

    @Test func turningTheFlagOffStylesTheTextAsMarkdown() {
        let storage = NSTextStorage()
        let controller = HighlightController(storage: storage, style: makeStyle())
        controller.isPlainText = true
        controller.load("# Heading\n")
        controller.isPlainText = false
        controller.styleAllNow()
        let reference = NSTextStorage(string: "# Heading\n", attributes: makeStyle().baseAttributes)
        #expect(firstDifference(storage, reference) != nil)
    }

    @Test func noCommandChangesPlainText() {
        let (controller, _) = makePlain("- item\n")
        let end = NSRange(location: 6, length: 0)
        let commands: [EditorCommand] = [
            .newline, .indent, .outdent, .deleteBackward, .typed("["), .typed("`"), .wrap(.bold), .heading(1),
            .toggleTask, .toggleComment, .link,
        ]
        for command in commands {
            #expect(controller.core.edit(for: command, selection: end) == nil)
            #expect(!controller.core.isAvailable(command, selection: end))
        }
    }

    @Test func markdownCommandsStillWorkWithoutTheFlag() {
        let session = EditorSession(text: "- item\n", clock: ManualClock())
        let controller = EditorController(session: session, configuration: EditorConfiguration(), appearance: .light)
        #expect(controller.core.edit(for: .newline, selection: NSRange(location: 6, length: 0)) != nil)
    }

    @Test func plainTextShowsTheTextAndSavesItLikeANote() {
        let (controller, session) = makePlain(sample)
        #expect(controller.textView.string == sample)
        #expect(!session.isDirty)
        controller.replace(NSRange(location: 0, length: 0), with: "x")
        #expect(controller.textView.string == "x" + sample)
    }
}
#endif
