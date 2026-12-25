import Foundation
import Testing

@testable import SharedUI

@Suite struct MenuBarShortcutsTests {
    private let command = CaptureDesk.Shortcut.command
    private let option = CaptureDesk.Shortcut.option

    private func shortcut(_ keyCode: Int, _ modifiers: Int) -> CaptureDesk.Shortcut {
        CaptureDesk.Shortcut(keyCode: keyCode, modifiers: modifiers)
    }

    @Test func theDefaultsAreTheQuickNoteAndTheNewTask() {
        let scratch = TestDefaults("MenuBarShortcutsTests")
        defer { scratch.cleanup() }
        let stored = CaptureDesk.globalShortcuts(scratch.defaults, dailyNotesEnabled: true)
        #expect(stored == [.quickNote: .standard, .newTask: shortcut(17, command | option)])
        #expect(stored[.newTask]?.display() == "⌥⌘T")
    }

    @Test func aCustomOrClearedQuickNoteShortcutIsKept() {
        let scratch = TestDefaults("MenuBarShortcutsTests")
        defer { scratch.cleanup() }
        let defaults = scratch.defaults
        defaults.set("49:2048", forKey: "menuBarShortcut")
        #expect(CaptureDesk.storedShortcut(defaults, for: .quickNote) == shortcut(49, option))
        defaults.set("", forKey: "menuBarShortcut")
        #expect(CaptureDesk.storedShortcut(defaults, for: .quickNote) == nil)
        #expect(CaptureDesk.globalShortcuts(defaults, dailyNotesEnabled: true)[.quickNote] == nil)
    }

    @Test func aShortcutOfAnotherActionIsFound() {
        let scratch = TestDefaults("MenuBarShortcutsTests")
        defer { scratch.cleanup() }
        let defaults = scratch.defaults
        #expect(CaptureDesk.action(using: .standard, besides: .newNote, in: defaults) == .quickNote)
        #expect(CaptureDesk.action(using: .standard, besides: .quickNote, in: defaults) == nil)
        defaults.set(shortcut(0, command | option).stored, forKey: CaptureDesk.GlobalAction.today.storageKey)
        #expect(CaptureDesk.action(using: shortcut(0, command | option), besides: .newNote, in: defaults) == .today)
    }

    @Test func aDefaultTheUserGaveToAnotherActionIsNotTaken() {
        let scratch = TestDefaults("MenuBarShortcutsTests")
        defer { scratch.cleanup() }
        let defaults = scratch.defaults
        // The quick note had ⌥⌘T before "New Task" got it as its default.
        defaults.set(shortcut(17, command | option).stored, forKey: "menuBarShortcut")
        #expect(CaptureDesk.storedShortcut(defaults, for: .newTask) == nil)
        #expect(CaptureDesk.storedShortcut(defaults, for: .quickNote) == shortcut(17, command | option))
    }

    @Test func todaysNoteHasNoShortcutWithoutDailyNotes() {
        let scratch = TestDefaults("MenuBarShortcutsTests")
        defer { scratch.cleanup() }
        let defaults = scratch.defaults
        defaults.set(shortcut(2, command | option).stored, forKey: CaptureDesk.GlobalAction.today.storageKey)
        #expect(CaptureDesk.globalShortcuts(defaults, dailyNotesEnabled: true)[.today] != nil)
        #expect(CaptureDesk.globalShortcuts(defaults, dailyNotesEnabled: false)[.today] == nil)
    }

    @Test func theSearchHasNoShortcutUntilOneIsRecorded() {
        let scratch = TestDefaults("MenuBarShortcutsTests")
        defer { scratch.cleanup() }
        let defaults = scratch.defaults
        #expect(CaptureDesk.globalShortcuts(defaults, dailyNotesEnabled: true)[.search] == nil)
        defaults.set(shortcut(3, command | option).stored, forKey: "menuBarSearchShortcut")
        #expect(
            CaptureDesk.globalShortcuts(defaults, dailyNotesEnabled: false)[.search] == shortcut(3, command | option))
        #expect(CaptureDesk.action(using: shortcut(3, command | option), besides: .newNote, in: defaults) == .search)
    }

    @Test func nothingIsRegisteredWithoutTheIcon() {
        let scratch = TestDefaults("MenuBarShortcutsTests")
        defer { scratch.cleanup() }
        scratch.defaults.set(false, forKey: CaptureDesk.iconEnabledKey)
        #expect(CaptureDesk.globalShortcuts(scratch.defaults, dailyNotesEnabled: true).isEmpty)
    }
}
