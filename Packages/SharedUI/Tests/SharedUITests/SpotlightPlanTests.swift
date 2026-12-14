import Foundation
import Testing

@testable import SharedUI

@Suite struct SpotlightPlanTests {
    private let vault = UUID()

    private typealias Candidate = SpotlightCandidate

    private func candidate(_ path: String, hash: String = "h1", title: String = "T", tags: [String] = []) -> Candidate {
        Candidate(path: path, title: title, tags: tags, hash: hash)
    }

    @Test func plainNotesAreIndexable() {
        #expect(
            SpotlightPlanner.isIndexable(path: "Garden/Plants.md", lockedFolders: [], settings: SpotlightSettings()))
    }

    @Test func lockedNotesAndNotesInLockedFoldersAreNot() {
        let settings = SpotlightSettings()
        #expect(!SpotlightPlanner.isIndexable(path: "Secret.md.n62lock", lockedFolders: [], settings: settings))
        #expect(
            !SpotlightPlanner.isIndexable(path: "Private/Deep/Two.md", lockedFolders: ["Private"], settings: settings))
        #expect(SpotlightPlanner.isIndexable(path: "Privateer/One.md", lockedFolders: ["Private"], settings: settings))
    }

    @Test func excludedFoldersAndSwitchedOffIndexingAreRespected() {
        let excluded = SpotlightSettings(excludedFolders: ["Work/Private"])
        #expect(!SpotlightPlanner.isIndexable(path: "Work/Private/a.md", lockedFolders: [], settings: excluded))
        #expect(SpotlightPlanner.isIndexable(path: "Work/Public/a.md", lockedFolders: [], settings: excluded))
        let off = SpotlightSettings(isEnabled: false)
        #expect(!SpotlightPlanner.isIndexable(path: "a.md", lockedFolders: [], settings: off))
    }

    @Test func internalAndNonNotePathsAreNot() {
        let settings = SpotlightSettings()
        #expect(!SpotlightPlanner.isIndexable(path: ".note62/x.md", lockedFolders: [], settings: settings))
        #expect(!SpotlightPlanner.isIndexable(path: "a/.hidden/x.md", lockedFolders: [], settings: settings))
        #expect(!SpotlightPlanner.isIndexable(path: "a/photo.png", lockedFolders: [], settings: settings))
    }

    @Test func aFirstPlanIndexesEverythingIndexable() {
        let plan = SpotlightPlanner.plan(
            vault: vault, candidates: [candidate("a.md"), candidate("b.md.n62lock"), candidate("c.md")],
            lockedFolders: [], settings: SpotlightSettings(), indexed: [:])
        #expect(plan.toIndex.map(\.path) == ["a.md", "c.md"])
        #expect(plan.toRemove.isEmpty)
    }

    @Test func onlyChangedNotesAreIndexedAgain() {
        let a = candidate("a.md"), b = candidate("b.md")
        let indexed = [
            SpotlightIdentifier.make(vault: vault, path: "a.md"): a.fingerprint,
            SpotlightIdentifier.make(vault: vault, path: "b.md"): b.fingerprint,
        ]
        let changed = candidate("b.md", hash: "h2")
        let plan = SpotlightPlanner.plan(
            vault: vault, candidates: [a, changed], lockedFolders: [], settings: SpotlightSettings(), indexed: indexed)
        #expect(plan.toIndex == [changed])
        #expect(plan.toRemove.isEmpty)
        let retitled = candidate("a.md", title: "New")
        let tagged = candidate("a.md", tags: ["x"])
        #expect(retitled.fingerprint != a.fingerprint && tagged.fingerprint != a.fingerprint)
    }

    @Test func aLockedNoteIsRemovedFromTheIndex() {
        let secret = candidate("Secret.md")
        let indexed = [SpotlightIdentifier.make(vault: vault, path: "Secret.md"): secret.fingerprint]
        // The note was locked: its file is `Secret.md.n62lock` now.
        let plan = SpotlightPlanner.plan(
            vault: vault, candidates: [candidate("Secret.md.n62lock")], lockedFolders: [],
            settings: SpotlightSettings(),
            indexed: indexed)
        #expect(plan.toIndex.isEmpty)
        #expect(plan.toRemove == [SpotlightIdentifier.make(vault: vault, path: "Secret.md")])
    }

    @Test func aFolderLockedAfterwardsAndANewExclusionRemoveTheirNotes() {
        let one = candidate("Private/One.md"), two = candidate("Work/Two.md")
        let indexed = [
            SpotlightIdentifier.make(vault: vault, path: one.path): one.fingerprint,
            SpotlightIdentifier.make(vault: vault, path: two.path): two.fingerprint,
        ]
        let plan = SpotlightPlanner.plan(
            vault: vault, candidates: [one, two], lockedFolders: ["Private"],
            settings: SpotlightSettings(excludedFolders: ["Work"]), indexed: indexed)
        #expect(plan.toIndex.isEmpty)
        #expect(plan.toRemove.count == 2)
    }

    @Test func switchingIndexingOffRemovesEverything() {
        let a = candidate("a.md")
        let indexed = [SpotlightIdentifier.make(vault: vault, path: "a.md"): a.fingerprint]
        let plan = SpotlightPlanner.plan(
            vault: vault, candidates: [a], lockedFolders: [], settings: SpotlightSettings(isEnabled: false),
            indexed: indexed)
        #expect(plan.toIndex.isEmpty)
        #expect(plan.toRemove.count == 1)
    }

    @Test func identifiersRoundTripAlsoWithColonsInThePath() throws {
        let id = SpotlightIdentifier.make(vault: vault, path: "Notes/a: b.md")
        let parsed = try #require(SpotlightIdentifier.parse(id))
        #expect(parsed.vault == vault && parsed.path == "Notes/a: b.md")
        #expect(SpotlightIdentifier.parse("nonsense") == nil)
        #expect(SpotlightIdentifier.parse(vault.uuidString + ":") == nil)
    }

    @Test func theExcerptSkipsTheFrontmatterAndCollapsesWhiteSpace() {
        let text = "---\ntitle: X\ntags: [a]\n---\n\n# Heading\n\nSome   text\nacross lines.\n"
        #expect(SpotlightPlanner.excerpt(from: text) == "# Heading Some text across lines.")
        #expect(SpotlightPlanner.excerpt(from: "---\nnot closed\n") == "--- not closed")
        let long = String(repeating: "word ", count: 400)
        #expect(SpotlightPlanner.excerpt(from: long).count == SpotlightPlanner.excerptLimit)
        #expect(SpotlightPlanner.excerpt(from: "") == "")
    }
}
