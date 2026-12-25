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
}
