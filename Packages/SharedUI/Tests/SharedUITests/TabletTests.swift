import EditorKit
import Foundation
import Testing

@testable import SharedUI

@Suite struct TabletShortcutTests {
    @Test func everyShortcutHasItsOwnKeys() {
        let chords = TabletShortcut.allCases.map(\.chord)
        #expect(Set(chords).count == chords.count)
    }

    @Test func noShortcutTakesAKeyOfTheEditor() {
        for shortcut in TabletShortcut.allCases {
            #expect(EditorKeyMap.command(for: shortcut.chord) == nil, "\(shortcut)")
        }
    }

    @Test func noShortcutTakesAKeyOfTheSystem() {
        for shortcut in TabletShortcut.allCases {
            #expect(!TabletShortcut.reserved.contains(shortcut.chord), "\(shortcut)")
        }
    }

    @Test func everyShortcutUsesTheCommandKey() {
        for shortcut in TabletShortcut.allCases { #expect(shortcut.chord.modifiers.contains(.command)) }
    }

    @Test func theKeysAreTheOnesOfTheMac() {
        #expect(TabletShortcut.newNote.chord == KeyChord("n", .command))
        #expect(TabletShortcut.newWindow.chord == KeyChord("n", [.command, .shift]))
        #expect(TabletShortcut.quickOpen.chord == KeyChord("o", .command))
        #expect(TabletShortcut.search.chord == KeyChord("k", .command))
        #expect(TabletShortcut.editorPreview.chord == KeyChord("e", .command))
        #expect(TabletShortcut.sideBySide.chord == KeyChord("e", [.command, .shift]))
        #expect(TabletShortcut.back.chord == KeyChord("[", .command))
        #expect(TabletShortcut.forward.chord == KeyChord("]", .command))
        #expect(TabletShortcut.today.chord == KeyChord("d", .command))
        #expect(TabletShortcut.previousDay.chord == KeyChord("left", [.command, .option]))
        #expect(TabletShortcut.nextDay.chord == KeyChord("right", [.command, .option]))
        #expect(TabletShortcut.closeWindow.chord == KeyChord("w", .command))
        #expect(TabletShortcut.openVault.chord == KeyChord("o", [.command, .shift]))
        #expect(TabletShortcut.favorite.chord == KeyChord("b", [.command, .shift]))
        #expect(TabletShortcut.archive.chord == KeyChord("a", [.command, .control]))
        #expect(TabletShortcut.lockAll.chord == KeyChord("l", .command))
        #expect(TabletShortcut.agent.chord == KeyChord("a", [.command, .shift]))
        #expect(TabletShortcut.settings.chord == KeyChord(",", .command))
        #expect(TabletShortcut.print.chord == KeyChord("p", .command))
        #expect(TabletShortcut.attachment.chord == KeyChord("u", [.command, .shift]))
        #expect(TabletShortcut.outline.chord == KeyChord("o", [.command, .option]))
        #expect(TabletShortcut.links.chord == KeyChord("b", [.command, .option]))
        #expect(TabletShortcut.properties.chord == KeyChord("i", [.command, .option]))
        #expect(TabletShortcut.toggleSidebar.chord == KeyChord("s", [.command, .control]))
    }

    @Test func everyShortcutHasAnActionInSomeState() {
        let full = TabletShortcutContext(
            hasNote: true, canGoBack: true, canGoForward: true, hasDailyNotes: true, windowCount: 2, canSplit: true,
            canFavorite: true, canArchive: true, canLock: true, canPrint: true, canAttach: true, hasLinks: true,
            hasProperties: true, canHideColumn: true)
        for shortcut in TabletShortcut.allCases { #expect(full.isEnabled(shortcut), "\(shortcut)") }
    }

    @Test func withoutANoteOnlyTheGeneralShortcutsWork() {
        let context = TabletShortcutContext()
        #expect(context.isEnabled(.newNote))
        #expect(context.isEnabled(.quickOpen))
        #expect(!context.isEnabled(.editorPreview))
        #expect(!context.isEnabled(.openNoteInNewWindow))
        // Only a column beside the note can be hidden.
        #expect(!context.isEnabled(.toggleSidebar))
        #expect(!context.isEnabled(.back))
        #expect(!context.isEnabled(.today))
        #expect(!context.isEnabled(.favorite) && !context.isEnabled(.archive) && !context.isEnabled(.lockAll))
    }

    @Test func sideBySideNeedsRoomAndNavigationNeedsHistory() {
        var context = TabletShortcutContext(hasNote: true)
        #expect(!context.isEnabled(.sideBySide))
        context.canSplit = true
        #expect(context.isEnabled(.sideBySide))
        context.canGoBack = true
        #expect(context.isEnabled(.back))
        #expect(!context.isEnabled(.forward))
    }

    @Test func theLastWindowIsNotClosedByTheShortcut() {
        #expect(!TabletShortcutContext(windowCount: 1).isEnabled(.closeWindow))
        #expect(TabletShortcutContext(windowCount: 2).isEnabled(.closeWindow))
    }
}

@Suite struct NoteLayoutPolicyTests {
    @Test func aWideColumnOfARegularWindowOffersSideBySide() {
        #expect(NoteLayoutPolicy.canSplit(isRegularWidth: true, columnWidth: 640))
        #expect(NoteLayoutPolicy.availableModes(isRegularWidth: true, columnWidth: 900) == ViewMode.allCases)
    }

    @Test func aNarrowColumnOrWindowFallsBackToSwitching() {
        #expect(!NoteLayoutPolicy.canSplit(isRegularWidth: true, columnWidth: 639))
        #expect(!NoteLayoutPolicy.canSplit(isRegularWidth: false, columnWidth: 900))
        #expect(NoteLayoutPolicy.availableModes(isRegularWidth: false, columnWidth: nil) == [.editor, .preview])
    }

    @Test func anUnmeasuredColumnIsJudgedByTheWindow() {
        #expect(NoteLayoutPolicy.canSplit(isRegularWidth: true, columnWidth: nil))
        #expect(!NoteLayoutPolicy.canSplit(isRegularWidth: false, columnWidth: nil))
    }

    @Test func theChosenModeComesBackWhenThereIsRoomAgain() {
        #expect(NoteLayoutPolicy.shown(.split, isRegularWidth: true, columnWidth: 500) == .editor)
        #expect(NoteLayoutPolicy.shown(.split, isRegularWidth: true, columnWidth: 800) == .split)
        #expect(NoteLayoutPolicy.shown(.preview, isRegularWidth: false, columnWidth: 300) == .preview)
    }

    @Test func theShortcutsToggleFromWhatIsOnScreen() {
        #expect(NoteLayoutPolicy.toggledEditorPreview(from: .editor) == .preview)
        #expect(NoteLayoutPolicy.toggledEditorPreview(from: .preview) == .editor)
        #expect(NoteLayoutPolicy.toggledSplit(from: .editor, canSplit: true) == .split)
        #expect(NoteLayoutPolicy.toggledSplit(from: .split, canSplit: true) == .editor)
        #expect(NoteLayoutPolicy.toggledSplit(from: .editor, canSplit: false) == .editor)
        #expect(NoteLayoutPolicy.toggledSplit(from: .preview, canSplit: false) == .preview)
    }
}

@Suite struct SceneRestorationTests {
    private let vault = UUID()
    private let other = UUID()

    private func step(
        _ state: SceneRestoration, open: UUID?, opening: Bool = false, known: Set<UUID>? = nil,
        switched: Bool = false, exists: Bool = true
    ) -> SceneRestoration.Step {
        state.step(
            openVault: open, isOpening: opening, knownVaults: known ?? [vault, other], alreadySwitched: switched,
            noteExists: { _ in exists })
    }

    @Test func theUserInfoOfAnActivityRoundTrips() {
        let state = SceneRestoration(vaultID: vault, notePath: "Projects/Plan.md")
        #expect(SceneRestoration(userInfo: state.userInfo) == state)
        let bare = SceneRestoration(vaultID: vault, notePath: nil)
        #expect(SceneRestoration(userInfo: bare.userInfo) == bare)
    }

    @Test func theStoredStringsRoundTrip() throws {
        let state = SceneRestoration(vaultID: vault, notePath: "A.md")
        let stored = state.stored
        #expect(SceneRestoration(storedVault: stored.vault, storedNote: stored.note) == state)
        let bare = SceneRestoration(vaultID: vault, notePath: nil)
        #expect(bare.stored.note.isEmpty)
        #expect(SceneRestoration(storedVault: bare.stored.vault, storedNote: "") == bare)
    }

    @Test func nothingStoredOrBrokenIsNoState() {
        #expect(SceneRestoration(storedVault: "", storedNote: "") == nil)
        #expect(SceneRestoration(storedVault: "not an id", storedNote: "A.md") == nil)
        #expect(SceneRestoration(userInfo: nil) == nil)
        #expect(SceneRestoration(userInfo: ["vault": 3]) == nil)
    }

    @Test func theNoteOfTheOpenVaultIsOpened() {
        let state = SceneRestoration(vaultID: vault, notePath: "A.md")
        #expect(step(state, open: vault) == .openNote("A.md"))
    }

    @Test func aMissingNoteOrNoNoteIsDone() {
        #expect(step(SceneRestoration(vaultID: vault, notePath: "A.md"), open: vault, exists: false) == .done)
        #expect(step(SceneRestoration(vaultID: vault, notePath: nil), open: vault) == .done)
    }

    @Test func itWaitsWhileAVaultIsBeingOpened() {
        let state = SceneRestoration(vaultID: vault, notePath: "A.md")
        #expect(step(state, open: nil, opening: true) == .wait)
        #expect(step(state, open: other, opening: true) == .wait)
    }

    @Test func aWindowWithoutAVaultOpensTheVaultOfItsState() {
        // Another window closed its vault and cleared the shared last vault: nothing was restored here.
        let state = SceneRestoration(vaultID: vault, notePath: "A.md")
        #expect(step(state, open: nil) == .switchVault(vault))
        #expect(step(state, open: nil, switched: true) == .done)
        #expect(step(state, open: nil, known: [other]) == .done)
    }

    @Test func anotherKnownVaultIsSwitchedToOnce() {
        let state = SceneRestoration(vaultID: vault, notePath: "A.md")
        #expect(step(state, open: other) == .switchVault(vault))
        #expect(step(state, open: other, switched: true) == .done)
    }

    @Test func aForgottenVaultIsNotRestored() {
        let state = SceneRestoration(vaultID: vault, notePath: "A.md")
        #expect(step(state, open: other, known: [other]) == .done)
    }
}
