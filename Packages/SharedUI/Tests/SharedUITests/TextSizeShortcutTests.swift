#if canImport(AppKit)
import AppKit
import Testing

@testable import SharedUI

@MainActor
@Suite(.serialized) struct TextSizeShortcutTests {
    @Test func charactersMapToActions() {
        #expect(TextSizeShortcut.action(forCharacter: "+") == .increase)
        #expect(TextSizeShortcut.action(forCharacter: "=") == .increase)
        #expect(TextSizeShortcut.action(forCharacter: "-") == .decrease)
        #expect(TextSizeShortcut.action(forCharacter: "0") == .reset)
        #expect(TextSizeShortcut.action(forCharacter: "1") == nil)
        #expect(TextSizeShortcut.action(forCharacter: "é") == nil)
    }

    @Test func onlyCommandAndShiftCount() throws {
        let layout = try #require(TextSizeShortcut.layout(named: "com.apple.keylayout.US"))
        // key 24 is "=" on the American keyboard
        #expect(TextSizeShortcut.action(modifiers: [.command], keyCode: 24, layout: layout) == .increase)
        #expect(TextSizeShortcut.action(modifiers: [.command, .shift], keyCode: 24, layout: layout) == .increase)
        // ⌘⇧- (cancel the task) and ⌘⇧0 are not the shortcuts of the size of the text
        #expect(TextSizeShortcut.action(modifiers: [.command, .shift], keyCode: 27, layout: layout) == nil)
        #expect(TextSizeShortcut.action(modifiers: [.command, .shift], keyCode: 29, layout: layout) == nil)
        #expect(TextSizeShortcut.action(modifiers: [], keyCode: 24, layout: layout) == nil)
        #expect(TextSizeShortcut.action(modifiers: [.command, .option], keyCode: 24, layout: layout) == nil)
        #expect(TextSizeShortcut.action(modifiers: [.command, .control], keyCode: 24, layout: layout) == nil)
    }

    @Test func americanKeyboard() throws {
        let layout = try #require(TextSizeShortcut.layout(named: "com.apple.keylayout.US"))
        #expect(TextSizeShortcut.character(forKeyCode: 24, layout: layout) == "=")
        #expect(TextSizeShortcut.character(forKeyCode: 27, layout: layout) == "-")
        #expect(TextSizeShortcut.character(forKeyCode: 29, layout: layout) == "0")
        #expect(TextSizeShortcut.action(modifiers: .command, keyCode: 27, layout: layout) == .decrease)
        #expect(TextSizeShortcut.action(modifiers: .command, keyCode: 29, layout: layout) == .reset)
        // ⌘1 (key 18) stays for what it is bound to
        #expect(TextSizeShortcut.action(modifiers: .command, keyCode: 18, layout: layout) == nil)
    }

    @Test func czechKeyboard() throws {
        let layout = try #require(TextSizeShortcut.layout(named: "com.apple.keylayout.Czech"))
        // "+" is on the key that is "1" on the American keyboard, "-" on the one next to the right Shift
        #expect(TextSizeShortcut.character(forKeyCode: 18, layout: layout) == "+")
        #expect(TextSizeShortcut.character(forKeyCode: 44, layout: layout) == "-")
        #expect(TextSizeShortcut.action(modifiers: .command, keyCode: 18, layout: layout) == .increase)
        #expect(TextSizeShortcut.action(modifiers: .command, keyCode: 44, layout: layout) == .decrease)
        // the number row types letters with accents without Shift: no other key is mistaken for a digit
        #expect(TextSizeShortcut.action(modifiers: .command, keyCode: 19, layout: layout) == nil)
    }

    @Test func numericKeypad() throws {
        let layout = try #require(TextSizeShortcut.layout(named: "com.apple.keylayout.Czech"))
        #expect(TextSizeShortcut.action(modifiers: .command, keyCode: 69, layout: layout) == .increase)
        #expect(TextSizeShortcut.action(modifiers: .command, keyCode: 78, layout: layout) == .decrease)
    }
}
#endif
