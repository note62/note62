import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// The block of excluded folders in `AGENTS.md` follows the settings (docs/08, "Vyloučené složky").
@MainActor
@Suite struct AgentPanelExcludedFileTests {
    struct Setup {
        let folder: TempFolder
        let session: VaultSession
        let settings: AgentSettingsModel
        let panel: AgentPanelModel
    }

    func setup(files: [String: String] = [:], excluded: [String] = []) async throws -> Setup {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n")
        for (path, text) in files { try folder.write(path, text) }
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        for path in excluded { settings.addExcludedFolder(path) }
        let panel = AgentPanelModel(session: session, settings: settings, mcpServers: { _ in [] })
        return Setup(folder: folder, session: session, settings: settings, panel: panel)
    }

    func finish(_ setup: Setup) {
        setup.panel.shutdown()
        setup.session.stop()
        withExtendedLifetime(setup.folder) {}
    }

    private func agentsFile(_ setup: Setup) -> String? { try? setup.folder.text("AGENTS.md") }

    @Test func noExcludedFolderLeavesTheVaultAlone() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        setup.panel.applySettings()
        #expect(agentsFile(setup) == nil)
    }

    @Test func excludingAFolderCreatesTheFileWithJustTheBlockAndUnexcludingEmptiesItWithoutDeleting() async throws {
        let setup = try await setup()
        defer { finish(setup) }
        setup.settings.addExcludedFolder("Personal")
        setup.panel.applySettings()
        #expect(agentsFile(setup) == ExcludedFoldersBlock.block(folders: ["Personal"]) + "\n")

        setup.settings.addExcludedFolder("Work/Private")
        setup.panel.applySettings()
        let both = try #require(agentsFile(setup))
        #expect(both.contains("- `Personal`\n- `Work/Private`\n"))

        setup.settings.removeExcludedFolder("Personal")
        setup.settings.removeExcludedFolder("Work/Private")
        setup.panel.applySettings()
        #expect(agentsFile(setup) == "")
    }

    @Test func theRulesOfTheOwnerStayAroundTheBlock() async throws {
        let rules = "# Rules\n\nBe brief.\n"
        let setup = try await setup(files: ["AGENTS.md": rules], excluded: ["Personal"])
        defer { finish(setup) }
        // The panel brings the file in line when it starts.
        let started = try #require(agentsFile(setup))
        #expect(started.hasPrefix(rules + "\n" + ExcludedFoldersBlock.startMarker))

        setup.settings.removeExcludedFolder("Personal")
        setup.settings.addExcludedFolder("Diary")
        setup.panel.applySettings()
        let changed = try #require(agentsFile(setup))
        #expect(changed.hasPrefix(rules) && changed.contains("`Diary`") && !changed.contains("`Personal`"))

        setup.settings.removeExcludedFolder("Diary")
        setup.panel.applySettings()
        #expect(agentsFile(setup) == rules)
    }

    @Test func theSettingsOfTheVaultDecideWhatIsListed() async throws {
        let setup = try await setup(excluded: ["Global"])
        defer { finish(setup) }
        #expect(agentsFile(setup)?.contains("`Global`") == true)
        let vault = setup.session.vault.id
        setup.settings.ensureOwnSettings(for: vault)
        setup.settings.updateSettings(for: vault) { $0.excludedFolders = ["OnlyHere"] }
        setup.panel.applySettings()
        let text = try #require(agentsFile(setup))
        #expect(text.contains("`OnlyHere`") && !text.contains("`Global`"))
    }
}
