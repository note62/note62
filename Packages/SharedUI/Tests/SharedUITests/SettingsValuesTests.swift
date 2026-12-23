import Foundation
import Testing
import ThemeKit

@testable import SharedUI

/// The values the Mac, the iPhone and the iPad share: the same keys, so a setting means the same on all of them.
struct SettingsValuesTests {
    @Test func theKeysAreTheOnesOfTheMac() {
        #expect(AttachmentSearchPreference.key == "searchesAttachments")
        #expect(EditorPreferences.textSizeKey == "editorFontSize")
        #expect(AttachmentInsertPreference.defaultsKey == "attachmentInsertPreference")
    }

    @Test func theChoiceOfThemesIsStoredUnderTheKeyOfTheMac() {
        let scratch = TestDefaults("settings-values")
        defer { scratch.cleanup() }
        let store = UserDefaultsAppearanceStore(defaults: scratch.defaults)
        var settings = AppearanceSettings()
        settings.lightTheme = "paper"
        settings.darkTheme = "night"
        store.save(settings)
        #expect(scratch.defaults.data(forKey: "appearanceSettings") != nil)
        #expect(store.load() == settings)
    }

    @Test func theSearchInAttachmentsKeepsTheStoredChoiceOverTheDefault() {
        let scratch = TestDefaults("settings-values")
        defer { scratch.cleanup() }
        #expect(AttachmentSearchPreference.isOn(in: scratch.defaults) == AttachmentSearchPreference.isOnByDefault)
        #expect(AttachmentSearchPreference.isOnByDefault)  // the tests run on the Mac
        scratch.defaults.set(false, forKey: AttachmentSearchPreference.key)
        #expect(!AttachmentSearchPreference.isOn(in: scratch.defaults))
        scratch.defaults.set(true, forKey: AttachmentSearchPreference.key)
        #expect(AttachmentSearchPreference.isOn(in: scratch.defaults))
    }

    @Test func theThemesOfTheDeviceAreInApplicationSupport() throws {
        let folder = try #require(AppearanceModel.deviceThemesFolder)
        #expect(folder.lastPathComponent == "Themes")
        #expect(folder.deletingLastPathComponent().lastPathComponent == "Note62")
    }

    @Test func foldersAreSeparatedByCommasWithoutSlashesAndSpaces() {
        #expect(FolderListText.folders(in: " Areas/ , ,Daily/Old") == ["Areas", "Daily/Old"])
        #expect(FolderListText.folders(in: "") == [])
    }
}
