import Foundation
import Testing

/// #848: the wizard of AGENTS.md must not run a nested modal loop from the action of a SwiftUI button (its controls
/// stayed dead). The window of the app target cannot be started in a test, so the source is checked.
@Suite("Window of the wizard of AGENTS.md (source)")
struct AgentWizardWindowSourceTests {
    // Built from parts so that the policy test of the packages (no call that shows a window) does not match this file.
    private static let modalLoop = "run" + "Modal"
    private static let modalSession = "NSApp." + "stopModal"

    private static func macSource(_ name: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("Apps/Note62-macOS/\(name)")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The part of the file from the declaration of the panel class on.
    private static func panelSource() throws -> String {
        let text = try macSource("AgentInstructionsAction.swift")
        let start = try #require(text.range(of: "final class AgentWizardPanel"))
        return String(text[start.lowerBound...])
    }

    @Test func thePanelIsAsyncAndHasNoModalLoop() throws {
        let panel = try Self.panelSource()
        #expect(panel.contains(") async -> AgentWizardAnswers?"))
        #expect(!panel.contains(Self.modalLoop))
        #expect(!panel.contains(Self.modalSession))
    }

    @Test func theWizardIsNotStartedSynchronouslyFromAnAction() throws {
        // every caller waits for the result in a task, none calls the (async) entry points directly in an action
        for name in ["AgentWizardOfferStrip.swift", "AgentVaultRulesSection.swift"] {
            let text = try Self.macSource(name)
            for line in text.split(separator: "\n")
            where line.contains("AgentInstructionsAction.runWizard") || line.contains("AgentInstructionsAction.edit") {
                #expect(line.contains("await"), "\(name): \(line)")
            }
            #expect(text.contains("Task {"), "\(name)")
        }
    }

    /// #853: the window is remembered per vault, so a request for another vault never brings the window of the first
    /// one forward (its answers would be written to the wrong vault).
    @Test func theWindowIsRememberedPerVault() throws {
        let panel = try Self.panelSource()
        #expect(!panel.contains("static var current"))
        #expect(panel.contains("private static var open: [String: AgentWizardPanel]"))
        #expect(panel.contains("static func ask(\n        vault: Vault,"))
        #expect(panel.contains("let key = vault.rootURL.standardizedFileURL.path"))
        #expect(panel.contains("if let existing = open[key]"))
        #expect(panel.contains("Self.open[vaultKey] === self"))
        let action = try Self.macSource("AgentInstructionsAction.swift")
        #expect(action.contains("AgentWizardPanel.ask(\n                vault: vault,"))
    }

    @Test func theWindowTakesTheColorsOfTheAppTheme() throws {
        let text = try Self.macSource("AgentInstructionsAction.swift")
        #expect(!text.contains("ChromePalette.fallback"))
        let view = try Self.macSource("AgentWizardView.swift")
        #expect(view.contains("appearance.active("))
    }
}
