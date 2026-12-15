import Foundation
import IndexKit
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct IndexDiagnosticsModelTests {
    /// A vault with an index built from its notes, and a model that checks them.
    private func makeModel(_ folder: TempFolder) async throws -> IndexDiagnosticsModel {
        let vault = try Vault.open(at: folder.url)
        let location = folder.url.deletingLastPathComponent().appendingPathComponent("index-" + UUID().uuidString)
        let index = try VaultIndex.open(vault: vault, directory: location)
        _ = try await VaultIndexer(vault: vault, index: index).sync()
        return IndexDiagnosticsModel(
            hasVault: { true }, source: { IndexDiagnosticsModel.Subject(vault: vault, index: index) })
    }

    @Test func withoutVaultThereIsNothingToCheck() async {
        let model = IndexDiagnosticsModel(session: nil)
        #expect(model.state == .noVault)
        #expect(!model.canRun)
        await model.run()
        #expect(model.state == .noVault)
    }

    @Test func aRunForChangesOnTheDiskKeepsTheIndexBusy() async throws {
        let folder = try TempFolder()
        try folder.write("A.md")
        let session = VaultSession(vault: try Vault.open(at: folder.url))
        session.indexState = .ready
        #expect(IndexDiagnosticsModel.indexIsUpToDate(in: session))
        session.applyIndexProgress(IndexProgress(phase: .writing, processed: 1, total: 10), number: 1)
        #expect(!IndexDiagnosticsModel.indexIsUpToDate(in: session))
        session.applyIndexProgress(nil, number: 2)
        #expect(IndexDiagnosticsModel.indexIsUpToDate(in: session))
        #expect(!IndexDiagnosticsModel.indexIsUpToDate(in: nil))
    }

    @Test func nothingRunsUntilTheUserAsks() async throws {
        let folder = try TempFolder()
        try folder.write("A.md")
        let model = try await makeModel(folder)
        #expect(model.state == .idle)
        #expect(model.canRun)
        #expect(model.comparison == nil)
    }

    @Test func matchingIndexAndDiskAreReportedAsEqual() async throws {
        let folder = try TempFolder()
        try folder.write("A.md")
        try folder.write("Sub/B.md")
        try folder.write(".obsidian/C.md")
        let model = try await makeModel(folder)
        await model.run()
        let comparison = try #require(model.comparison)
        #expect(comparison.indexNotes == 3)
        #expect(comparison.diskNotes == 3)
        #expect(comparison.indexNotesInHiddenFolders == 1)
        #expect(comparison.isConsistent)
        #expect(model.indexOnlyShown.isEmpty && model.diskOnlyShown.isEmpty)
    }

    @Test func differencesCarryPathsAndReasons() async throws {
        let folder = try TempFolder()
        try folder.write("Gone.md")
        try folder.write("Kept.md")
        let model = try await makeModel(folder)
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("Gone.md"))
        try folder.write("New.md")
        await model.run()
        let comparison = try #require(model.comparison)
        #expect(comparison.indexNotes == 2)
        #expect(comparison.diskNotes == 2)
        #expect(model.indexOnlyShown.map(\.path) == ["Gone.md"])
        #expect(model.indexOnlyShown.first?.reason == .missing)
        #expect(model.diskOnlyShown.map(\.path) == ["New.md"])
        #expect(model.diskOnlyShown.first?.reason == .notIndexed)
        #expect(model.hiddenEntries == 0)
    }

    @Test func checkDoesNotChangeTheIndex() async throws {
        let folder = try TempFolder()
        try folder.write("A.md")
        let model = try await makeModel(folder)
        try folder.write("B.md")
        await model.run()
        await model.run()
        let comparison = try #require(model.comparison)
        #expect(comparison.indexNotes == 1)
        #expect(comparison.diskNotes == 2)
    }

    @Test func longListsAreCutAndTheRestIsCounted() async throws {
        let folder = try TempFolder()
        try folder.write("A.md")
        let model = try await makeModel(folder)
        let extra = IndexDiagnosticsModel.listLimit + 5
        for number in 0..<extra { try folder.write("New/N\(number).md") }
        await model.run()
        #expect(model.diskOnlyShown.count == IndexDiagnosticsModel.listLimit)
        #expect(model.hiddenEntries == 5)
        #expect(model.comparison?.diskOnly.count == extra)
    }

    @Test func missingIndexIsAnError() async {
        let model = IndexDiagnosticsModel(hasVault: { true }, source: { nil })
        await model.run()
        #expect(model.state == .failed(IndexDiagnosticsText.indexNotReady))
        #expect(model.canRun)
    }

    @Test func startRunsTheCheckInTheBackground() async throws {
        let folder = try TempFolder()
        try folder.write("A.md")
        let model = try await makeModel(folder)
        model.start()
        for _ in 0..<200 where model.comparison == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(model.comparison?.isConsistent == true)
    }

    @Test func everyReasonHasAText() {
        let reasons: [IndexComparison.Reason] = [
            .missing, .otherSpelling("a.md"), .ignored, .symbolicLink, .notRegularFile, .notReached, .notIndexed,
            .problem(.symbolicLink), .problem(.unreadable), .problem(.notUTF8), .problem(.duplicateDirectory),
            .problem(.invalidFrontmatter),
        ]
        for reason in reasons { #expect(!IndexDiagnosticsText.reason(reason).isEmpty) }
        #expect(IndexDiagnosticsText.reason(.otherSpelling("Zebra.md")).contains("Zebra.md"))
    }
}
