import Foundation
import LockKit
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct ScanDestinationTests {
    private let titles = QuickCaptureModel.Titles(quickNote: "Quick note", photo: "Photo", scan: "Scan")
    /// The smallest page a PDF can be made from: a 1x1 PNG.
    private let page = Data(
        base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4//8/AwAI/AL+X8nUAQAAAABJRU5ErkJggg==")!

    private func model(_ session: VaultSession, support: TempFolder) -> QuickCaptureModel {
        QuickCaptureModel(
            session: session, titles: titles,
            scans: ScanDrafts(applicationSupport: support.url, vaultID: session.vault.id))
    }

    private func read(_ folder: TempFolder, _ path: String) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func theDefaultFollowsWhereTheScanStartedAndWhatCanTakeIt() {
        let outside = ScanQuestion(fromOutside: true, dailyNotesEnabled: true, dailyNoteIsProtected: false)
        #expect(outside.preferred == .dailyNote && outside.choices == [.dailyNote, .inbox, .otherNote])
        let inside = ScanQuestion(fromOutside: false, dailyNotesEnabled: true, dailyNoteIsProtected: false)
        #expect(inside.preferred == .inbox && inside.choices == [.dailyNote, .inbox, .otherNote])
        let off = ScanQuestion(fromOutside: true, dailyNotesEnabled: false, dailyNoteIsProtected: false)
        #expect(off.preferred == .inbox && off.choices == [.inbox, .otherNote] && !off.dailyNoteIsProtected)
        let locked = ScanQuestion(fromOutside: true, dailyNotesEnabled: true, dailyNoteIsProtected: true)
        #expect(locked.preferred == .inbox && locked.choices == [.inbox, .otherNote] && locked.dailyNoteIsProtected)
    }

    @Test func theDailyNoteIsMadeAndGetsTheLinkAtItsEnd() async throws {
        let folder = try TempFolder()
        let support = try TempFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = model(session, support: support)
        await model.takeScan([page], fromOutside: true)
        #expect(model.pendingScan?.question.preferred == .dailyNote)
        await model.storeScan(to: .dailyNote)
        #expect(model.scanFailure == nil && model.pendingScan == nil)
        let stored = try #require(model.storedScan)
        let text = try read(folder, stored.path)
        #expect(text.hasSuffix(".pdf]]\n") || text.hasSuffix(".pdf)\n"))
        #expect(session.openNotePath == nil)
        let drafts = ScanDrafts(applicationSupport: support.url, vaultID: session.vault.id)
        #expect(await drafts.recover(into: session, name: "Scan").isEmpty)
    }

    @Test func aChosenNoteGetsTheLinkAsAParagraphAndTheInboxGetsANote() async throws {
        let folder = try TempFolder()
        let support = try TempFolder()
        try folder.write("List.md", "- one\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = model(session, support: support)
        await model.takeScan([page])
        await model.storeScan(to: .note("List.md"))
        #expect(try read(folder, "List.md").hasPrefix("- one\n\n"))
        #expect(model.storedScan == StoredScan(path: "List.md", name: "List"))
        await model.takeScan([page])
        await model.storeScan(to: .inbox)
        #expect(model.storedScan?.path.hasPrefix("Inbox/") == true)
    }

    @Test func pagesThatCannotBeStoredStayAndAreStoredLater() async throws {
        let folder = try TempFolder()
        let support = try TempFolder()
        try folder.write("Secret.md.n62lock", "locked bytes")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let drafts = ScanDrafts(applicationSupport: support.url, vaultID: session.vault.id)
        let model = model(session, support: support)
        await model.takeScan([page])
        await model.storeScan(to: .note("Secret.md.n62lock"))
        #expect(model.scanFailure == .locked && model.pendingScan != nil && model.storedScan == nil)
        // While the question is open the recovery leaves the pages alone.
        #expect(await drafts.recover(into: session, name: "Scan").isEmpty)
        model.keepScanForLater()
        let recovered = await drafts.recover(into: session, name: "Scan")
        #expect(recovered.count == 1 && recovered.first?.hasPrefix("Inbox/") == true)
        #expect(await drafts.recover(into: session, name: "Scan").isEmpty)
    }

    /// The system ends the app while the question is open: what was kept is all that is left.
    @Test func pagesOfAnEndedRunAreRecoveredAndDiscardedPagesAreNot() async throws {
        let folder = try TempFolder()
        let support = try TempFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let drafts = ScanDrafts(applicationSupport: support.url, vaultID: session.vault.id)
        let model = model(session, support: support)
        await model.takeScan([page])
        model.discardScan()
        #expect(await drafts.recover(into: session, name: "Scan").isEmpty)
        await model.takeScan([page])
        let id = try #require(model.pendingScan?.id)
        drafts.files.release(id)
        #expect(await drafts.recover(into: session, name: "Scan").count == 1)
    }
}
