import AgentKit
import EditorKit
import Foundation
import IndexKit
import Testing
import VaultKit

@testable import SharedUI

/// Which badges of the vault the slash menu of the editor offers, and in what order.
@MainActor
@Suite struct BadgeSourcesTests {
    private func use(
        _ text: String, _ color: String = "gray", path: String, uses: Int = 1, age: Double = 0
    ) -> BadgeUse {
        BadgeUse(text: text, color: color, path: path, uses: uses, modified: Date(timeIntervalSince1970: 1000 - age))
    }

    private func vault(_ paths: [String]) throws -> (TempFolder, Vault) {
        let folder = try TempFolder()
        for path in paths { try folder.write(path, "text\n") }
        return (folder, try Vault.open(at: folder.url))
    }

    /// The paths of `paths` whose badges are offered with these settings.
    private func allowed(_ paths: [String], vault: Vault, preferences: UserDefaults?) -> [String] {
        paths.filter(BadgeSources.access(vault: vault, preferences: preferences).canUseNow)
    }

    @Test func mostUsedFirstThenTheNewestAndEveryColorOnItsOwn() {
        let ranked = BadgeSources.ranked(
            [
                use("old", path: "a.md", age: 100), use("fresh", path: "b.md"),
                use("often", path: "a.md", uses: 2, age: 100), use("often", path: "b.md"),
                use("often", "red", path: "a.md", age: 50), use("bad", "pink", path: "a.md"),
            ], counted: { _ in true })
        #expect(
            ranked.map(\.badge) == [
                EditorBadge(text: "often", color: .gray), EditorBadge(text: "fresh", color: .gray),
                EditorBadge(text: "often", color: .red), EditorBadge(text: "old", color: .gray),
            ])
    }

    @Test func onlyTheNotesOfTheOfferedRowsAreLookedAt() {
        let candidates = BadgeSources.ranked(
            (0..<100).map { use("badge \($0)", path: "\($0).md", age: Double($0)) }, counted: { _ in true })
        var asked: [String] = []
        let offered = BadgeSources.offered(candidates, limit: 3) { path in
            asked.append(path)
            return path != "0.md"
        }
        #expect(offered.map(\.text) == ["badge 1", "badge 2", "badge 3"])
        #expect(asked == ["0.md", "1.md", "2.md", "3.md"])
    }

    @Test func aLockedOrMissingNoteOffersNothing() throws {
        let (folder, vault) = try vault(["a.md", "twin.md", "payload.md", "marked.md"])
        try folder.write("twin.md.n62lock", "N62LOCK 1\n")
        try folder.write("locked.md.n62lock", "N62LOCK 1\n")
        // Overwritten in place with the locked format, before the index caught up.
        try folder.write("payload.md", "N62LOCK 1\n")
        try folder.write("marked.md", "\u{FEFF}N62LOCK 1\n")
        let paths = ["a.md", "twin.md", "payload.md", "marked.md", "locked.md", "gone.md"]
        #expect(allowed(paths, vault: vault, preferences: nil) == ["a.md"])
        _ = folder
    }

    @Test func theFoldersTheVaultIgnoresAreLeftOut() throws {
        let (folder, vault) = try vault(["a.md", ".trash/b.md", ".note62/c.md"])
        #expect(allowed(["a.md", ".trash/b.md", ".note62/c.md"], vault: vault, preferences: nil) == ["a.md"])
        _ = folder
    }

    @Test func theFoldersExcludedFromAgentsAreLeftOut() throws {
        let (folder, vault) = try vault(["a.md", "Private/b.md"])
        let scratch = TestDefaults("badges-agents")
        var settings = AgentSettings()
        settings.excludedFolders = ["private"]
        UserDefaultsAgentSettingsStore(defaults: scratch.defaults).saveOverride(settings, for: vault.id)
        #expect(allowed(["a.md", "Private/b.md"], vault: vault, preferences: scratch.defaults) == ["a.md"])
        _ = folder
    }

    @Test func theFoldersExcludedFromSpotlightAreLeftOut() throws {
        let (folder, vault) = try vault(["a.md", "Hidden/b.md"])
        let scratch = TestDefaults("badges-spotlight")
        SpotlightSettingsStore.update({ $0.exclude(folder: "Hidden") }, in: scratch.defaults)
        #expect(allowed(["a.md", "Hidden/b.md"], vault: vault, preferences: scratch.defaults) == ["a.md"])
        _ = folder
    }

    @Test func aSessionOffersTheBadgesOfItsNotes() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "[new]{.badge .green}\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(session.editorBadges() == [EditorBadge(text: "new", color: .green)])
        // A note locked in place is left out at once, the kept ranking does not serve it.
        try folder.write("a.md", "N62LOCK 1\n")
        #expect(session.editorBadges().isEmpty)
    }
}
