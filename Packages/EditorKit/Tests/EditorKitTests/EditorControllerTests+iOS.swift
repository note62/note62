#if canImport(UIKit) && !canImport(AppKit)
import Foundation
import Testing
import ThemeKit
import UIKit

@testable import EditorKit

@MainActor
private func makeController(_ text: String, selection: NSRange? = nil) -> (EditorController, EditorSession) {
    let session = EditorSession(text: text, clock: ManualClock())
    let controller = EditorController(session: session, configuration: EditorConfiguration(), appearance: .light)
    controller.textView.selectedRange = selection ?? NSRange(location: (text as NSString).length, length: 0)
    return (controller, session)
}

@MainActor @Suite struct EditorControllerIOSTests {
    @Test func showsTheTextOfTheSession() {
        let (controller, session) = makeController("# Title\n")
        #expect(controller.textView.text == "# Title\n")
        #expect(!session.isDirty)
    }

    @Test func enterContinuesAList() {
        let (controller, session) = makeController("- a")
        let allowed = controller.textView(
            controller.textView, shouldChangeTextIn: NSRange(location: 3, length: 0), replacementText: "\n")
        #expect(!allowed)
        #expect(controller.textView.text == "- a\n- ")
        #expect(controller.textView.selectedRange == NSRange(location: 6, length: 0))
        #expect(session.isDirty)
    }

    @Test func enterInAParagraphIsLeftToUIKit() {
        let (controller, _) = makeController("text")
        #expect(
            controller.textView(
                controller.textView, shouldChangeTextIn: NSRange(location: 4, length: 0), replacementText: "\n"))
    }

    @Test func typingABracketCompletesIt() {
        let (controller, _) = makeController("a ")
        let allowed = controller.textView(
            controller.textView, shouldChangeTextIn: NSRange(location: 2, length: 0), replacementText: "(")
        #expect(!allowed)
        #expect(controller.textView.text == "a ()")
        #expect(controller.textView.selectedRange == NSRange(location: 3, length: 0))
    }

    @Test func backspaceRemovesAnEmptyPair() {
        let (controller, _) = makeController("a ()", selection: NSRange(location: 3, length: 0))
        let allowed = controller.textView(
            controller.textView, shouldChangeTextIn: NSRange(location: 2, length: 1), replacementText: "")
        #expect(!allowed)
        #expect(controller.textView.text == "a ")
    }

    @Test func aKeyThatOnlyMovesTheSelectionIsNotAnEdit() {
        let (controller, session) = makeController("(a)", selection: NSRange(location: 2, length: 0))
        let allowed = controller.textView(
            controller.textView, shouldChangeTextIn: NSRange(location: 2, length: 0), replacementText: ")")
        #expect(!allowed)
        #expect(controller.textView.selectedRange == NSRange(location: 3, length: 0))
        #expect(!session.isDirty)
    }

    @Test func deletingASelectedBracketIsNotABackspaceOfAPair() {
        let (controller, session) = makeController("a()", selection: NSRange(location: 2, length: 1))
        let allowed = controller.textView(
            controller.textView, shouldChangeTextIn: NSRange(location: 2, length: 1), replacementText: "")
        #expect(allowed)
        #expect(controller.textView.text == "a()")
        #expect(!session.isDirty)
    }

    @Test func anotherSessionForTheSameViewTakesOver() {
        let (controller, first) = makeController("one")
        let second = EditorSession(text: "two", clock: ManualClock())
        controller.use(second)
        #expect(controller.textView.text == "two")
        let again = StringBuffer()
        first.attach(again)
        #expect(again.text == "one")
    }

    @Test func tabOutsideAListInsertsATab() {
        let (controller, _) = makeController("word")
        let tab = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(EditorTextView.handleShortcut(_:)))
        #expect(!controller.textView.canPerformAction(#selector(EditorTextView.handleShortcut(_:)), withSender: tab))
        // Even if the command is run, the tab is not lost.
        controller.textView.handleShortcut(tab)
        #expect(controller.textView.text == "word\t")
    }

    @Test func tabInAListIsAShortcutAndInACodeBlockIsNot() {
        let tab = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(EditorTextView.handleShortcut(_:)))
        let action = #selector(EditorTextView.handleShortcut(_:))
        let (list, _) = makeController("- a")
        #expect(list.textView.canPerformAction(action, withSender: tab))
        let (code, _) = makeController("```\n- a")
        #expect(!code.textView.canPerformAction(action, withSender: tab))
    }

    @Test func noRegisteredKeyCommandTakesAKeyForNothing() throws {
        // On a plain word every registered command is available exactly when its edit would change something.
        let (controller, _) = makeController("word", selection: NSRange(location: 4, length: 0))
        let action = #selector(EditorTextView.handleShortcut(_:))
        let commands = try #require(controller.textView.keyCommands)
        for command in commands {
            guard command.action == action, let input = command.input else { continue }
            var modifiers = KeyModifiers()
            if command.modifierFlags.contains(.command) { modifiers.insert(.command) }
            if command.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
            if command.modifierFlags.contains(.alternate) { modifiers.insert(.option) }
            let key =
                [UIKeyCommand.inputUpArrow: "up", UIKeyCommand.inputDownArrow: "down", "\t": "tab", "\r": "return"][
                    input]
                ?? input
            let expected = EditorKeyMap.command(for: KeyChord(key, modifiers)).flatMap {
                EditorCommands.edit($0, in: "word" as NSString, selection: NSRange(location: 4, length: 0))
            }
            #expect(
                controller.textView.canPerformAction(action, withSender: command) == (expected != nil),
                "\(key) \(modifiers)")
        }
        // Tab, ⇧Tab, ⌥↑, ⌥↓, ⌘Enter and the task states do nothing on a plain word.
        let silent = commands.filter {
            ["\t", UIKeyCommand.inputUpArrow, UIKeyCommand.inputDownArrow, "\r"].contains($0.input ?? "")
        }
        #expect(!silent.isEmpty)
        for command in silent { #expect(!controller.textView.canPerformAction(action, withSender: command)) }
    }

    @Test func aNewFontSizeKeepsTheFontsOfTheSyntax() throws {
        let (controller, _) = makeController("# Title\n\ntext **bold**\n")
        var configuration = EditorConfiguration()
        configuration.fontSize = 20
        controller.update(configuration: configuration, appearance: .light)
        let storage = controller.textView.textStorage
        let string = storage.string as NSString
        let title = try #require(
            storage.attribute(.font, at: string.range(of: "Title").location, effectiveRange: nil) as? UIFont)
        let bold = try #require(
            storage.attribute(.font, at: string.range(of: "bold").location, effectiveRange: nil) as? UIFont)
        let plain = try #require(
            storage.attribute(.font, at: string.range(of: "text").location, effectiveRange: nil) as? UIFont)
        // A first level heading is 1.3x the size of the text (docs/03).
        #expect(title.pointSize == 26)
        #expect(bold.pointSize == 20)
        #expect(bold.fontDescriptor.symbolicTraits.contains(.traitBold))
        #expect(plain.pointSize == 20)
        #expect(!plain.fontDescriptor.symbolicTraits.contains(.traitBold))
    }

    @Test func shortcutsWrapTheSelection() {
        let (controller, _) = makeController("word", selection: NSRange(location: 0, length: 4))
        #expect(controller.textView.shortcutHandler?(KeyChord("b", .command)) == true)
        #expect(controller.textView.text == "**word**")
    }

    @Test func theHardwareShortcutsAreRegistered() {
        let (controller, _) = makeController("word")
        let inputs = Set((controller.textView.keyCommands ?? []).compactMap(\.input))
        #expect(inputs.contains("b"))
        #expect(inputs.contains("\t"))
        #expect(inputs.contains(UIKeyCommand.inputUpArrow))
    }

    @Test func aChangeFromDiskIsMergedAndKeepsTheCaret() {
        let (controller, session) = makeController("one\ntwo\nthree", selection: NSRange(location: 12, length: 0))
        _ = session.externalChange("one\n2\nthree")
        #expect(controller.textView.text == "one\n2\nthree")
        #expect(controller.textView.selectedRange == NSRange(location: 10, length: 0))
        #expect(!session.isDirty)
    }

    @Test func theBarInsertsATask() {
        let (controller, session) = makeController("note")
        controller.perform(.task)
        #expect(controller.textView.text == "- [ ] note")
        #expect(session.isDirty)
    }

    @Test func theBarWrapsTheSelection() {
        let (controller, _) = makeController("word", selection: NSRange(location: 0, length: 4))
        controller.perform(.bold)
        #expect(controller.textView.text == "**word**")
    }
}
#endif
