import Testing

@testable import SharedUI

@Suite struct SettingsSectionTests {
    @Test func theSectionsAreGroupedInTheOrderOfTheList() {
        #expect(SettingsSection.Group.application.sections == [.general, .appearance, .editor, .tasks])
        #expect(SettingsSection.Group.vault.sections == [.folders, .homePage, .search, .security, .sync])
        #expect(SettingsSection.Group.agent.sections == [.agent])
        #expect(SettingsSection.Group.advanced.sections == [.diagnostics])
        let listed = SettingsSection.Group.allCases.flatMap(\.sections)
        #expect(listed == SettingsSection.allCases)
    }

    @Test func aStoredSectionIsRestored() {
        for section in SettingsSection.allCases {
            #expect(SettingsSection(stored: section.rawValue) == section)
        }
    }

    @Test func theNamesOfTheOldTabsStillOpenTheirSections() {
        // The values the old window stored (and the app and the debug arguments still set).
        let old = ["general", "appearance", "editor", "tasks", "security", "sync", "agent", "diagnostics"]
        for name in old {
            #expect(SettingsSection(stored: name).rawValue == name)
        }
    }

    @Test func theOldVaultTabOpensTheFoldersOrTheSearchItShowedLast() {
        #expect(SettingsSection(stored: "vault") == .folders)
        #expect(SettingsSection(stored: "vault", legacyVaultPart: "roles") == .folders)
        #expect(SettingsSection(stored: "vault", legacyVaultPart: "search") == .search)
        #expect(SettingsSection(stored: "vault", legacyVaultPart: "unknown") == .folders)
        // The part matters only for the old tab.
        #expect(SettingsSection(stored: "sync", legacyVaultPart: "search") == .sync)
    }

    @Test func nothingOrSomethingUnknownIsGeneral() {
        #expect(SettingsSection(stored: nil) == .general)
        #expect(SettingsSection(stored: "") == .general)
        #expect(SettingsSection(stored: "trash") == .general)
        #expect(SettingsSection.default == .general)
    }

    @Test func theSectionsOfTheVaultAreTheOnesThatNameTheVault() {
        let ofVault = SettingsSection.allCases.filter(\.appliesToVault)
        #expect(ofVault == [.folders, .homePage, .search, .security, .sync, .agent, .diagnostics])
    }

    @Test func theStorageKeysAreStable() {
        #expect(SettingsSection.storageKey == "settingsTab")
        #expect(SettingsSection.legacyVaultPartKey == "vaultSettingsSection")
    }
}
