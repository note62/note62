import Testing

@testable import SharedUI

@Suite struct VaultSettingsSectionTests {
    @Test func theSectionsAreListedInTheOrderOfTheSwitch() {
        #expect(VaultSettingsSection.allCases == [.roles, .search])
        #expect(VaultSettingsSection.allCases.map(\.id) == ["roles", "search"])
    }

    @Test func aStoredSectionIsRestored() {
        for section in VaultSettingsSection.allCases {
            #expect(VaultSettingsSection(stored: section.rawValue) == section)
        }
    }

    @Test func nothingOrSomethingUnknownIsTheDefaultSection() {
        #expect(VaultSettingsSection(stored: nil) == .roles)
        #expect(VaultSettingsSection(stored: "") == .roles)
        #expect(VaultSettingsSection(stored: "trash") == .roles)
        #expect(VaultSettingsSection.default == .roles)
    }

    @Test func theStorageKeyIsStable() {
        #expect(VaultSettingsSection.storageKey == "vaultSettingsSection")
    }
}
