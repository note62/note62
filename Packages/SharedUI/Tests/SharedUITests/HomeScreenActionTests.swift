import Foundation
import Testing

@testable import SharedUI

@MainActor
@Suite struct HomeScreenActionTests {
    @Test func theMenuOffersWhatTheDeviceAndTheVaultCanDo() {
        let all = HomeScreenAction.offered(canScan: true, dailyNotes: true)
        #expect(all == [.scanDocument, .newNote, .newTask, .today])
        #expect(HomeScreenAction.offered(canScan: false, dailyNotes: false) == [.newNote, .newTask])
        for action in HomeScreenAction.allCases { #expect(HomeScreenAction(type: action.type) == action) }
        #expect(HomeScreenAction(type: "newNote") == nil)
    }

    @Test func anActionGoesToItsWindowOnceTheVaultIsReady() {
        let inbox = HomeScreenInbox()
        inbox.post(.newNote, to: "a")
        #expect(inbox.waiting(for: "b") == nil && inbox.ready(for: "a") == nil)
        #expect(inbox.waiting(for: "a") == .newNote)
        inbox.makeReady(for: "b")
        #expect(inbox.ready(for: "a") == nil)
        inbox.makeReady(for: "a")
        #expect(inbox.ready(for: "a") == .newNote && inbox.waiting(for: "a") == nil)
        inbox.finish(for: "a")
        #expect(inbox.ready(for: "a") == nil)
    }

    /// The scanner does not wait for the vault: its pages are kept for the vault used last and asked about later.
    @Test func pagesScannedBeforeTheVaultIsOpenAreAskedAboutOrRecovered() async throws {
        let folder = try TempFolder()
        let support = try TempFolder()
        let page = Data(
            base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4//8/AwAI/AL+X8nUAQAAAABJRU5ErkJggg==")!
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let drafts = ScanDrafts(applicationSupport: support.url, vaultID: session.vault.id)
        let first = try #require(
            await KeptScan.keep([page], vaultID: session.vault.id, applicationSupport: support.url))
        #expect(await drafts.recover(into: session, name: "Scan").isEmpty)
        let model = QuickCaptureModel(
            session: session, titles: .init(quickNote: "Quick note", photo: "Photo", scan: "Scan"), scans: drafts)
        model.ask(first, fromOutside: true)
        #expect(model.pendingScan?.question.preferred == .dailyNote)
        model.discardScan()

        let second = try #require(
            await KeptScan.keep([page], vaultID: session.vault.id, applicationSupport: support.url))
        second.release()
        #expect(await drafts.recover(into: session, name: "Scan").count == 1)
        let none = await KeptScan.keep([], vaultID: session.vault.id, applicationSupport: support.url)
        #expect(none?.vaultID == nil)
    }

    @Test func aTaskFromOutsideNeverEmptiesAnOpenOrStoredDraft() async throws {
        let folder = try TempFolder()
        let support = try TempFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let titles = QuickCaptureModel.Titles(quickNote: "Quick note", photo: "Photo", scan: "Scan")
        let drafts = CaptureDraftStore(applicationSupport: support.url, vaultID: session.vault.id)
        let first = QuickCaptureModel(session: session, titles: titles, drafts: drafts)
        first.beginText(.inbox)
        first.draft = "Half a thought"
        await first.beginTextFromOutside(.task)
        #expect(first.textKind == .inbox && first.draft == "Half a thought")
        await first.persistDraft()

        // The app was ended: the stored draft comes back instead of an empty task.
        let second = QuickCaptureModel(session: session, titles: titles, drafts: drafts)
        await second.beginTextFromOutside(.task)
        #expect(second.textKind == .inbox && second.draft == "Half a thought")
        second.cancelText()
        await second.beginTextFromOutside(.task)
        #expect(second.textKind == .task && second.draft.isEmpty)
    }

    @Test func pagesThatAreOnlyInMemoryAreNeverGivenUp() async throws {
        let support = try TempFolder()
        // A file where the storage folder would be: nothing can be written there.
        try support.write("blocked", "")
        let page = Data(
            base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4//8/AwAI/AL+X8nUAQAAAABJRU5ErkJggg==")!
        let vault = UUID()
        let unwritten = try #require(
            await KeptScan.keep(
                [page], vaultID: vault, applicationSupport: support.url.appendingPathComponent("blocked")))
        let written = try #require(await KeptScan.keep([page], vaultID: vault, applicationSupport: support.url))
        var scans = KeptScans()
        scans.add(unwritten)
        scans.add(written)
        guard case .stuck = scans.next(vaultID: UUID(), canAsk: false), scans.count == 2 else {
            Issue.record("the only copy was given up")
            return
        }
        guard case .wait = scans.next(vaultID: vault, canAsk: false) else {
            Issue.record("asked over an open question")
            return
        }
        guard case .ask = scans.next(vaultID: vault, canAsk: true) else {
            Issue.record("not asked")
            return
        }
        guard case .leftForLater = scans.next(vaultID: nil, canAsk: false), scans.isEmpty else {
            Issue.record("pages on the disk wait in memory")
            return
        }
    }
}
