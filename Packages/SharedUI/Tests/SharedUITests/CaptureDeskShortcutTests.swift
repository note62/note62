import Foundation
import Testing
import VaultKit

@testable import SharedUI

@Suite struct CaptureDeskShortcutTests {
    private func defaults() -> UserDefaults {
        let name = "CaptureDeskShortcutTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func theDefaultIsOptionCommandN() {
        let standard = CaptureDesk.Shortcut.standard
        #expect(standard.keyCode == 45)
        #expect(standard.modifiers == CaptureDesk.Shortcut.command | CaptureDesk.Shortcut.option)
        #expect(standard.isValid)
        #expect(CaptureDesk.storedShortcut(defaults()) == standard)
    }

    @Test func aShortcutSurvivesStoring() {
        let shortcut = CaptureDesk.Shortcut(
            keyCode: 0, modifiers: CaptureDesk.Shortcut.control | CaptureDesk.Shortcut.shift)
        #expect(CaptureDesk.Shortcut(stored: shortcut.stored) == shortcut)
    }

    @Test func theShortcutIsWrittenLikeInMenus() {
        #expect(CaptureDesk.Shortcut.standard.display() == "⌥⌘N")
        let all =
            CaptureDesk.Shortcut.control | CaptureDesk.Shortcut.option | CaptureDesk.Shortcut.shift
            | CaptureDesk.Shortcut.command
        #expect(CaptureDesk.Shortcut(keyCode: 49, modifiers: all).display() == "⌃⌥⇧⌘Space")
        #expect(CaptureDesk.Shortcut(keyCode: 200, modifiers: CaptureDesk.Shortcut.command).display() == "⌘#200")
    }

    @Test func theLabelOfTheRecordedLayoutIsShownAndSurvivesStoring() {
        // Key code 16 is Y on a US keyboard and Z on a German one: the label is what the user saw.
        let german = CaptureDesk.Shortcut(keyCode: 16, modifiers: CaptureDesk.Shortcut.command, label: "z")
        #expect(german.display() == "⌘Z")
        #expect(CaptureDesk.Shortcut(stored: german.stored)?.label == "Z")
        let sign = CaptureDesk.Shortcut(keyCode: 43, modifiers: CaptureDesk.Shortcut.control, label: ",")
        #expect(sign.display() == "⌃,")
        #expect(CaptureDesk.Shortcut(stored: sign.stored)?.display() == "⌃,")
        #expect(german == CaptureDesk.Shortcut(keyCode: 16, modifiers: CaptureDesk.Shortcut.command))
    }

    @Test func theSpaceBarIsNamedByTheCaller() {
        let space = CaptureDesk.Shortcut(keyCode: 49, modifiers: CaptureDesk.Shortcut.option, label: " ")
        #expect(space.display(spaceName: "Mezerník") == "⌥Mezerník")
    }

    @Test func aKeyWithoutCommandOptionOrControlIsRefused() {
        #expect(!CaptureDesk.Shortcut(keyCode: 45, modifiers: 0).isValid)
        #expect(!CaptureDesk.Shortcut(keyCode: 45, modifiers: CaptureDesk.Shortcut.shift).isValid)
        #expect(CaptureDesk.Shortcut(stored: "45:0") == nil)
        #expect(CaptureDesk.Shortcut(stored: "45:512") == nil)
    }

    @Test func otherModifierBitsAreDropped() {
        let shortcut = CaptureDesk.Shortcut(keyCode: 45, modifiers: CaptureDesk.Shortcut.command | 0x10000)
        #expect(shortcut.modifiers == CaptureDesk.Shortcut.command)
    }

    @Test func anEmptyOrBrokenValueMeansOff() {
        let defaults = defaults()
        defaults.set("", forKey: CaptureDesk.shortcutKey)
        #expect(CaptureDesk.storedShortcut(defaults) == nil)
        defaults.set("nonsense", forKey: CaptureDesk.shortcutKey)
        #expect(CaptureDesk.storedShortcut(defaults) == nil)
        defaults.set("-1:256", forKey: CaptureDesk.shortcutKey)
        #expect(CaptureDesk.storedShortcut(defaults) == nil)
    }

    @Test func aChangeOfTheNoteOrAFolderAboveItOrALostEventMayAffectIt() {
        let path = "Inbox/Capture.md"
        #expect(CaptureDesk.affects([.changed("Inbox/Capture.md")], note: path))
        #expect(CaptureDesk.affects([.subtreeChanged("Inbox")], note: path))
        #expect(CaptureDesk.affects([.rescan], note: path))
        #expect(!CaptureDesk.affects([.changed("Inbox/Other.md"), .subtreeChanged("Notes")], note: path))
        #expect(!CaptureDesk.affects([], note: path))
    }
}
