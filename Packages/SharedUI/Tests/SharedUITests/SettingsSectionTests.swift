import Foundation
import Testing

@testable import SharedUI

@Suite struct SettingsSectionTests {
    @Test func theSectionsAreGroupedInTheOrderOfTheList() {
        #expect(
            SettingsSection.Group.application.sections == [
                .general, .appearance, .editor, .tasks, .menuBar, .support,
            ])
        #expect(SettingsSection.Group.vault.sections == [.folders, .homePage, .search, .attachments, .security, .sync])
        #expect(SettingsSection.Group.agent.sections == [.agents, .agentRules, .mcp, .agentHistory])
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
        let old = ["general", "appearance", "editor", "tasks", "security", "sync", "diagnostics"]
        for name in old {
            #expect(SettingsSection(stored: name).rawValue == name)
        }
    }

    @Test func theOldAgentSectionOpensTheAgentsPage() {
        #expect(SettingsSection(stored: "agent") == .agents)
        #expect(SettingsSection.agent == .agents)
        #expect(SettingsSection(stored: "agentRules") == .agentRules)
        #expect(SettingsSection(stored: "mcp") == .mcp)
        #expect(SettingsSection(stored: "agentHistory") == .agentHistory)
    }

    @Test func aStoredOldAgentSectionIsRewrittenToTheAgentsPage() {
        withDefaults(["settingsTab": "agent"]) { defaults in
            SettingsSection.migrateLegacyStorage(in: defaults)
            #expect(defaults.string(forKey: "settingsTab") == "agents")
        }
    }

    @Test func theOldVaultTabOpensTheFolders() {
        #expect(SettingsSection(stored: "vault") == .folders)
    }

    /// A throwaway suite of defaults with the given values; its domain is removed after the check.
    private func withDefaults(_ values: [String: String], _ check: (UserDefaults) -> Void) {
        let scratch = TestDefaults("SettingsSectionTests")
        defer { scratch.cleanup() }
        let defaults = scratch.defaults
        for (key, value) in values { defaults.set(value, forKey: key) }
        check(defaults)
    }

    @Test func theOldVaultTabBecomesTheSectionItShowedLastAndTheOldKeyGoes() {
        withDefaults(["settingsTab": "vault", "vaultSettingsSection": "search"]) { search in
            SettingsSection.migrateLegacyStorage(in: search)
            #expect(search.string(forKey: "settingsTab") == "search")
            #expect(search.object(forKey: "vaultSettingsSection") == nil)
        }
        withDefaults(["settingsTab": "vault", "vaultSettingsSection": "roles"]) { roles in
            SettingsSection.migrateLegacyStorage(in: roles)
            #expect(roles.string(forKey: "settingsTab") == "folders")
            #expect(roles.object(forKey: "vaultSettingsSection") == nil)
        }
        withDefaults(["settingsTab": "vault"]) { none in
            SettingsSection.migrateLegacyStorage(in: none)
            #expect(none.string(forKey: "settingsTab") == "folders")
        }
    }

    @Test func otherSectionsAreLeftAloneAndALaterVaultIsNotFollowingTheOldPart() {
        withDefaults(["settingsTab": "sync", "vaultSettingsSection": "search"]) { sync in
            SettingsSection.migrateLegacyStorage(in: sync)
            #expect(sync.string(forKey: "settingsTab") == "sync")
            #expect(sync.object(forKey: "vaultSettingsSection") == nil)
            // The key is gone, so `vault` stored later (a debug argument) opens the folders.
            sync.set("vault", forKey: "settingsTab")
            SettingsSection.migrateLegacyStorage(in: sync)
            #expect(sync.string(forKey: "settingsTab") == "folders")
        }
    }

    @Test func nothingOrSomethingUnknownIsGeneral() {
        #expect(SettingsSection(stored: nil) == .general)
        #expect(SettingsSection(stored: "") == .general)
        #expect(SettingsSection(stored: "trash") == .general)
        #expect(SettingsSection.default == .general)
    }

    @Test func theSectionsOfTheVaultAreTheOnesThatNameTheVault() {
        let ofVault = SettingsSection.allCases.filter(\.appliesToVault)
        #expect(
            ofVault == [
                .folders, .homePage, .search, .attachments, .security, .sync, .agents, .agentRules, .mcp, .agentHistory,
                .diagnostics,
            ])
    }

    @Test func theStorageKeysAreStable() {
        #expect(SettingsSection.storageKey == "settingsTab")
        #expect(SettingsSection.legacyVaultPartKey == "vaultSettingsSection")
    }
}
