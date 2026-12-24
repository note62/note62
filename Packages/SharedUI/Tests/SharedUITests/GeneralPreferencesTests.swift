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
        #expect(DefaultViewMode.lastUsed.mode(current: .preview) == .preview)
        #expect(DefaultViewMode.lastUsed.mode(current: .split) == .split)
    }

    @Test func aFixedDefaultReplacesTheMode() {
        #expect(DefaultViewMode.preview.mode(current: .editor) == .preview)
        #expect(DefaultViewMode.split.mode(current: .editor) == .split)
        #expect(DefaultViewMode.editor.mode(current: .preview) == .editor)
    }

    @Test func onlyRestoreOpensTheLastVault() {
        #expect(StartupBehavior.restore.restoresLastVault)
        #expect(StartupBehavior.homePage.restoresLastVault)
        #expect(!StartupBehavior.empty.restoresLastVault)
    }
}
