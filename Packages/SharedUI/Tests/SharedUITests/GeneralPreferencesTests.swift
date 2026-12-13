import Testing

@testable import SharedUI

struct GeneralPreferencesTests {
    @Test func unknownOrMissingStoredValuesKeepTheOldBehavior() {
        #expect(DefaultViewMode(stored: nil) == .lastUsed)
        #expect(DefaultViewMode(stored: "nonsense") == .lastUsed)
        #expect(StartupBehavior(stored: nil) == .restore)
        #expect(StartupBehavior(stored: "nonsense") == .restore)
    }

    @Test func storedValuesRoundTrip() {
        for choice in DefaultViewMode.allCases { #expect(DefaultViewMode(stored: choice.rawValue) == choice) }
        for choice in StartupBehavior.allCases { #expect(StartupBehavior(stored: choice.rawValue) == choice) }
    }

    @Test func lastUsedNeverChangesTheMode() {
        let choice = DefaultViewMode.lastUsed
        #expect(choice.mode(current: .preview, previousPath: "a.md", newPath: "b.md") == .preview)
        #expect(choice.mode(current: .split, previousPath: nil, newPath: "b.md") == .split)
    }

    @Test func aNewlyOpenedNoteUsesTheDefault() {
        #expect(DefaultViewMode.preview.mode(current: .editor, previousPath: "a.md", newPath: "b.md") == .preview)
        #expect(DefaultViewMode.split.mode(current: .editor, previousPath: nil, newPath: "b.md") == .split)
        #expect(DefaultViewMode.editor.mode(current: .preview, previousPath: "a.md", newPath: "b.md") == .editor)
    }

    @Test func theSameNoteKeepsTheModeTheUserChose() {
        #expect(DefaultViewMode.editor.mode(current: .preview, previousPath: "a.md", newPath: "a.md") == .preview)
    }

    @Test func noNoteLeavesTheModeAlone() {
        #expect(DefaultViewMode.preview.mode(current: .editor, previousPath: "a.md", newPath: nil) == .editor)
    }

    @Test func onlyRestoreOpensTheLastVault() {
        #expect(StartupBehavior.restore.restoresLastVault)
        #expect(!StartupBehavior.empty.restoresLastVault)
    }
}
