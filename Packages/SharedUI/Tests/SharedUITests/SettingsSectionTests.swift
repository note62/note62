import Foundation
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

    @Test func theOldVaultTabOpensTheFolders() {
        #expect(SettingsSection(stored: "vault") == .folders)
    }

    private func defaults(_ values: [String: String]) -> UserDefaults {
        let name = "SettingsSectionTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        for (key, value) in values { defaults.set(value, forKey: key) }
        return defaults
    }

    @Test func theOldVaultTabBecomesTheSectionItShowedLastAndTheOldKeyGoes() {
        let search = defaults(["settingsTab": "vault", "vaultSettingsSection": "search"])
        SettingsSection.migrateLegacyStorage(in: search)
        #expect(search.string(forKey: "settingsTab") == "search")
        #expect(search.object(forKey: "vaultSettingsSection") == nil)

        let roles = defaults(["settingsTab": "vault", "vaultSettingsSection": "roles"])
        SettingsSection.migrateLegacyStorage(in: roles)
        #expect(roles.string(forKey: "settingsTab") == "folders")
        #expect(roles.object(forKey: "vaultSettingsSection") == nil)

        let none = defaults(["settingsTab": "vault"])
        SettingsSection.migrateLegacyStorage(in: none)
        #expect(none.string(forKey: "settingsTab") == "folders")
    }

    @Test func otherSectionsAreLeftAloneAndALaterVaultIsNotFollowingTheOldPart() {
        let sync = defaults(["settingsTab": "sync", "vaultSettingsSection": "search"])
        SettingsSection.migrateLegacyStorage(in: sync)
        #expect(sync.string(forKey: "settingsTab") == "sync")
        #expect(sync.object(forKey: "vaultSettingsSection") == nil)
        // The key is gone, so `vault` stored later (a debug argument) opens the folders.
        sync.set("vault", forKey: "settingsTab")
        SettingsSection.migrateLegacyStorage(in: sync)
        #expect(sync.string(forKey: "settingsTab") == "folders")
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
