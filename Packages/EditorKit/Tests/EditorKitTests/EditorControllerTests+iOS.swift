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
    @Test(arguments: [true, false])
    func aNoteToBeWrittenInTakesTheKeyboardOfThePhoneUnlessItIsOnlyRead(isEditable: Bool) {
        let (controller, session) = makeController("# Title\n\n", selection: NSRange(location: 0, length: 0))
        controller.textView.isEditable = isEditable
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        window.addSubview(controller.textView)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        session.placeCaret(.end)
        #expect(controller.textView.selectedRange == NSRange(location: 9, length: 0))
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        #expect(controller.textView.isFirstResponder == (isEditable && isPhone))
    }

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

/// A text input that turns every line of dashes into an em dash after it edits, as UIKit did.
private final class MeddlingTextView: UITextView {
    private func meddle() {
        textStorage.mutableString.replaceOccurrences(
            of: "---", with: "\u{2014}", range: NSRange(location: 0, length: textStorage.length))
    }

    override func insertText(_ text: String) {
        super.insertText(text)
        meddle()
    }

    override func deleteBackward() {
        super.deleteBackward()
        meddle()
    }
}

/// An edit of the app reaches the text exactly as given (#1378). The text input of a view that is not first
/// responder ignores `smartDashesType` and turned a line of `---` into an em dash, also in the header of the note.
@MainActor @Suite(.serialized) struct EditorAppEditTests {
    /// The damage needs a process whose keyboard was up once: another field takes the focus and gives it up.
    init() async throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let other = UITextView(frame: window.bounds)
        window.addSubview(other)
        window.makeKeyAndVisible()
        #expect(other.becomeFirstResponder())
        try await Task.sleep(for: .milliseconds(500))
        other.resignFirstResponder()
        try await Task.sleep(for: .milliseconds(200))
        window.isHidden = true
    }

    nonisolated private static let added = "---\nid: 00000000-0000-0000-0000-000000000000\n---\n"
    nonisolated private static let note = "---\ntype: a\nsource: b\nid: c\n---\nbody -- x\n\n| --- |\n"

    private func edit(_ controller: EditorController, at location: Int, _ text: String) {
        controller.apply(
            TextEdit(
                range: NSRange(location: location, length: 0), replacement: text,
                selection: NSRange(location: location, length: 0)))
    }

    /// Repeated edits, as the saves and the attachments of a note make them.
    private func rounds(on start: String) -> (EditorController, expected: [String]) {
        let (controller, _) = makeController(start)
        var texts = [start]
        for round in 1...3 {
            let atStart = Self.added + texts[texts.count - 1]
            edit(controller, at: 0, Self.added)
            texts.append(atStart)
            let atEnd = atStart + "![[\(round).png]]\n---\n"
            edit(controller, at: (atStart as NSString).length, "![[\(round).png]]\n---\n")
            texts.append(atEnd)
        }
        return (controller, texts)
    }

    @Test(arguments: ["", "body\n", EditorAppEditTests.note]) func keepsTheBytes(start: String) {
        let (controller, texts) = rounds(on: start)
        #expect(controller.textView.text == texts.last)
    }

    @Test func staysUndoableStepByStep() throws {
        let (controller, texts) = rounds(on: Self.note)
        let manager = try #require(controller.textView.undoManager)
        #expect(manager.canUndo)
        while manager.canUndo { manager.undo() }
        #expect(controller.textView.text == texts.first)
        while manager.canRedo { manager.redo() }
        #expect(controller.textView.text == texts.last)
    }

    @Test func theSaveRepairAddsTheHeaderAsItIs() {
        let session = EditorSession(text: Self.added + "body\n", clock: ManualClock())
        session.prepare = { $0.hasPrefix("---\nid:") ? $0 : Self.added + $0 }
        let controller = EditorController(session: session, configuration: EditorConfiguration(), appearance: .light)
        for _ in 1...3 {
            // The user deletes the header, then the note is saved.
            controller.textView.textStorage.replaceCharacters(
                in: NSRange(location: 0, length: (Self.added as NSString).length), with: "")
            session.userDidEdit()
            session.repairForSave()
            #expect(controller.textView.text == Self.added + "body\n")
        }
    }

    /// Typing before and after an edit of the app: every step of undo gives a text that was there.
    @Test func undoAroundTypingGivesTheTextsBack() async throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let start = "one\n"
        let (controller, session) = makeController(start)
        controller.textView.frame = window.bounds
        window.addSubview(controller.textView)
        window.makeKeyAndVisible()
        #expect(controller.textView.becomeFirstResponder())
        let view = controller.textView
        func pause() async throws { try await Task.sleep(for: .milliseconds(100)) }
        view.insertText("a")
        try await pause()
        edit(controller, at: 0, Self.added)
        try await pause()
        view.selectedRange = NSRange(location: (view.text as NSString).length, length: 0)
        view.insertText("b")
        try await pause()
        let last = Self.added + "one\nab"
        #expect(view.text == last)
        let manager = try #require(view.undoManager)
        var steps = 0
        while manager.canUndo, steps < 10 {
            manager.undo()
            steps += 1
            try await pause()
        }
        #expect(view.text == start)
        while manager.canRedo, steps > 0 {
            manager.redo()
            steps -= 1
            try await pause()
        }
        #expect(view.text == last)
        #expect(session.isDirty)
        window.isHidden = true
    }

    @Test func deletesAndReplacesARange() {
        let (controller, session) = makeController(Self.note)
        controller.apply(
            TextEdit(
                range: NSRange(location: 4, length: 8), replacement: "",
                selection: NSRange(location: 4, length: 0)))
        #expect(controller.textView.text == "---\nsource: b\nid: c\n---\nbody -- x\n\n| --- |\n")
        controller.apply(
            TextEdit(
                range: NSRange(location: 0, length: (controller.textView.text as NSString).length),
                replacement: Self.note, selection: NSRange(location: 0, length: 0)))
        #expect(controller.textView.text == Self.note)
        #expect(session.isDirty)
    }

    /// The editor under the preview is read-only to keep the keys out; an edit of the app still gets in.
    @Test func writesIntoTheEditorCoveredByThePreview() {
        let (controller, _) = makeController("body\n")
        var configuration = EditorConfiguration()
        configuration.isHidden = true
        controller.update(configuration: configuration, appearance: .light)
        edit(controller, at: 0, Self.added)
        #expect(controller.textView.text == Self.added + "body\n")
        #expect(controller.textView.isEditable == configuration.isEditable)
    }

    /// A note that is read-only for real is not written into, not even by the check behind the text input.
    @Test func leavesAReadOnlyNoteAlone() {
        let (controller, session) = makeController("body\n")
        var configuration = EditorConfiguration()
        configuration.isEditable = false
        controller.update(configuration: configuration, appearance: .light)
        edit(controller, at: 0, Self.added)
        #expect(controller.textView.text == "body\n")
        #expect(!session.isDirty)
    }

    /// The keyboard does not correct the word before the caret when the app edits the text.
    @Test func leavesTheTypedWordAsItIs() async throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        let (controller, _) = makeController("")
        controller.textView.frame = window.bounds
        window.addSubview(controller.textView)
        window.makeKeyAndVisible()
        #expect(controller.textView.becomeFirstResponder())
        for key in "Teh" { controller.textView.insertText(String(key)) }
        try await Task.sleep(for: .milliseconds(300))
        edit(controller, at: 3, " -- x\n---\n")
        try await Task.sleep(for: .milliseconds(300))
        #expect(controller.textView.text == "Teh -- x\n---\n")
        window.isHidden = true
    }

    /// The comparison of the whole text is paid by every edit of the app, also while typing: timed on 1 MB.
    @Test func comparesALargeNoteQuickly() {
        let line = "- [ ] a task with some words -- and dashes ---\n"
        let text = String(repeating: line, count: 1_048_576 / line.utf8.count)
        let view = UITextView(usingTextLayoutManager: true)
        view.text = text
        let clock = ContinuousClock()
        let compare = clock.measure {
            for _ in 0..<10 {
                let before = view.textStorage.string as NSString
                let expected = before.replacingCharacters(in: NSRange(location: 6, length: 1), with: "b")
                _ = (view.textStorage.string as NSString).isEqual(to: expected)
            }
        }
        let edit = clock.measure {
            for _ in 0..<10 { view.writeExactly("b", in: NSRange(location: 6, length: 1)) }
        }
        print("PERF compare x10 \(compare) edit x10 \(edit)")
    }

    /// The check behind the text input: what it changes on its own is put right.
    @Test(arguments: ["x", ""]) func correctsATextViewThatChangesTheText(replacement: String) {
        let view = MeddlingTextView()
        view.text = "---\nbody\n---\n"
        #expect(view.writeExactly(replacement, in: NSRange(location: 4, length: 4)))
        #expect(view.text == "---\n\(replacement)\n---\n")
        #expect(view.selectedRange == NSRange(location: 4 + replacement.count, length: 0))
        #expect(view.undoManager?.canUndo == false)
    }
}
#endif
