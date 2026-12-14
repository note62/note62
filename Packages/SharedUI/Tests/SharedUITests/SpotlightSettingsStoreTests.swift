import Foundation
import Testing

@testable import SharedUI

@Suite struct SpotlightSettingsStoreTests {
    private func defaults() -> (UserDefaults, String) {
        let name = "spotlight-settings-test-" + UUID().uuidString
        return (UserDefaults(suiteName: name)!, name)
    }

    @Test func settingsRoundTripThroughTheDefaultsAndStartWithEverythingIndexed() {
        let (defaults, name) = defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(SpotlightSettingsStore.load(defaults) == SpotlightSettings())
        let chosen = SpotlightSettings(isEnabled: false, excludedFolders: ["Archive", "Work/Private"])
        SpotlightSettingsStore.save(chosen, to: defaults)
        #expect(SpotlightSettingsStore.load(defaults) == chosen)
    }

    @Test func unreadableStoredSettingsFallBackToTheDefaults() {
        let (defaults, name) = defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(Data("nonsense".utf8), forKey: SpotlightSettingsStore.key)
        #expect(SpotlightSettingsStore.load(defaults) == SpotlightSettings())
    }

    @Test func excludingAFolderKeepsTheListFreeOfRedundantEntries() {
        var settings = SpotlightSettings(excludedFolders: ["Work/Old", "Archive"])
        let inside = settings.exclude(folder: "Work/Old/2020")
        let again = settings.exclude(folder: "Archive")
        let root = settings.exclude(folder: "")
        #expect(!inside && !again && !root)
        let parent = settings.exclude(folder: "Work")
        #expect(parent)
        #expect(settings.excludedFolders == ["Archive", "Work"])
        // A name that only starts with an excluded one is another folder.
        let sibling = settings.exclude(folder: "Workshop")
        #expect(sibling)
        #expect(settings.excludedFolders == ["Archive", "Work", "Workshop"])
    }

    @Test func includingAFolderTakesOnlyThatEntryOff() {
        var settings = SpotlightSettings(excludedFolders: ["Archive", "Work"])
        settings.include(folder: "Work")
        #expect(settings.excludedFolders == ["Archive"])
        settings.include(folder: "Unknown")
        #expect(settings.excludedFolders == ["Archive"])
    }

    @Test func theOfferedFoldersLeaveOutTheRootAndWhatIsCovered() {
        let settings = SpotlightSettings(excludedFolders: ["Work"])
        let offered = settings.excludableFolders(among: ["", "Archive", "Work", "Work/Old", "Workshop"])
        #expect(offered == ["Archive", "Workshop"])
    }

    @Test func aChangeIsAppliedToWhatIsStoredNowNotToAStaleCopy() {
        let (defaults, name) = defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        // Two windows load the same settings; each then changes a different thing.
        let windowA = SpotlightSettingsStore.load(defaults)
        let windowB = SpotlightSettingsStore.load(defaults)
        #expect(windowA == windowB)
        SpotlightSettingsStore.update({ $0.isEnabled = false }, in: defaults)
        let result = SpotlightSettingsStore.update({ $0.exclude(folder: "Archive") }, in: defaults)
        #expect(result == SpotlightSettings(isEnabled: false, excludedFolders: ["Archive"]))
        SpotlightSettingsStore.update({ $0.exclude(folder: "Work") }, in: defaults)
        SpotlightSettingsStore.update({ $0.include(folder: "Archive") }, in: defaults)
        #expect(
            SpotlightSettingsStore.load(defaults) == SpotlightSettings(isEnabled: false, excludedFolders: ["Work"]))
    }
}
