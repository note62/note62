import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// A kept scan of quick capture while the Inbox, where it would go by itself, is protected (#1393).
@MainActor
@Suite struct ProtectedKeptScanTests {
    private let titles = QuickCaptureModel.Titles(quickNote: "Quick note", photo: "Photo", scan: "Scan")
    private let page = Data(
        base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4//8/AwAI/AL+X8nUAQAAAABJRU5ErkJggg==")!

    private func start() async throws -> (TempFolder, VaultSession) {
        let folder = try lockNotesFolder()
        try folder.write("Inbox/Kept.md", "# Kept\n")
        let session = try await makeLockSession(folder, services: lockServices())
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        return (folder, session)
    }

    private func drafts(_ container: TempFolder, _ session: VaultSession) -> ScanDrafts {
        ScanDrafts(applicationSupport: container.url, vaultID: session.vault.id)
    }

    /// Readable PDFs below `url`.
    private func readable(_ url: URL) -> [String] { filesContaining("%PDF", below: url) }

    @Test func aScanIsKeptEncryptedWhileTheInboxIsProtected() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        _ = try await session.lockFolder("Inbox")
        let container = try TempFolder()
        let model = QuickCaptureModel(session: session, titles: titles, scans: drafts(container, session))

        await model.takeScan([page])

        #expect(model.pendingScan?.isKept == true)
        #expect(filesContaining("N62LOCK", below: container.url).count == 1)
        #expect(readable(container.url).isEmpty)
        model.keepScanForLater()
        // The next opening, still locked: the public key is enough.
        let notes = await drafts(container, session).recover(into: session, name: "Scan")

        #expect(notes == ["Inbox/Scan.md.n62lock"])
        #expect(filesContaining("N62LOCK", below: container.url).isEmpty)
        #expect(readable(folder.url).isEmpty)
    }

    /// Kept while the app did not have the vault yet: it is sealed when the vault turns out to protect the Inbox.
    @Test func aReadableKeptScanIsSealedInsteadOfStayingReadable() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let container = try TempFolder()
        let kept = try #require(
            await KeptScan.keep([page], vaultID: session.vault.id, applicationSupport: container.url))
        #expect(readable(container.url).count == 1)
        kept.release()
        _ = try await session.lockFolder("Inbox")

        let notes = await drafts(container, session).recover(into: session, name: "Scan")

        #expect(notes == ["Inbox/Scan.md.n62lock"])
        #expect(readable(container.url).isEmpty)
        #expect(filesContaining("N62LOCK", below: container.url).isEmpty)
        #expect(readable(folder.url).isEmpty)
    }

    @Test func withoutTheKeysAReadableKeptScanIsNotLost() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        _ = try await session.lockFolder("Inbox")
        let container = try TempFolder()
        let kept = try #require(
            await KeptScan.keep([page], vaultID: session.vault.id, applicationSupport: container.url))
        kept.release()
        try folder.remove(".note62/locked.json")
        try folder.remove(".note62/lock-keys")

        #expect(await drafts(container, session).recover(into: session, name: "Scan").isEmpty)

        #expect(readable(container.url).count == 1)
    }

    @Test func aSealedScanStoredElsewhereLeavesNoCopy() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        _ = try await session.lockFolder("Inbox")
        try folder.write("List.md", "- one\n")
        await session.reload()
        let container = try TempFolder()
        let model = QuickCaptureModel(session: session, titles: titles, scans: drafts(container, session))
        await model.takeScan([page])

        await model.storeScan(to: .note("List.md"))

        #expect(model.scanFailure == nil && model.pendingScan == nil)
        #expect(filesContaining("N62LOCK", below: container.url).isEmpty)
        #expect(readable(container.url).isEmpty)
    }

    /// One byte over the limit of a protected attachment: encrypting holds several copies of the file in memory.
    private var tooBig: Data {
        var pdf = Data("%PDF".utf8)
        pdf.count = LockedAttachment.maximumPlainSize + 1
        return pdf
    }

    @Test func aScanOverTheLimitIsNotSealed() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        _ = try await session.lockFolder("Inbox")
        let container = try TempFolder()

        #expect(!session.sealKeptScan(tooBig, id: UUID(), in: drafts(container, session)))

        #expect(filesContaining("N62LOCK", below: container.url).isEmpty)
        #expect(session.attachmentFailure?.message.contains("50") == true)
        #expect(readable(folder.url).isEmpty)
    }

    /// Kept readable before the Inbox was known to be protected: it is not lost and not encrypted either.
    @Test func aReadableKeptScanOverTheLimitStaysAsItWas() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let container = try TempFolder()
        #expect(drafts(container, session).files.keep(tooBig, id: UUID()))
        _ = try await session.lockFolder("Inbox")

        #expect(await drafts(container, session).recover(into: session, name: "Scan").isEmpty)

        #expect(readable(container.url).count == 1)
        #expect(filesContaining("N62LOCK", below: container.url).isEmpty)
        #expect(session.attachmentFailure != nil)
        #expect(readable(folder.url).isEmpty)
    }

    /// The pages stay on the screen, in memory only, and the question says why they are not kept.
    @Test func theQuestionOfAScanOverTheLimitSaysSo() async throws {
        let (folder, session) = try await start()
        // The keys are in the folder: it stays until the end.
        defer { withExtendedLifetime(folder) { session.stop() } }
        _ = try await session.lockFolder("Inbox")
        let container = try TempFolder()
        let scans = drafts(container, session)
        let id = UUID()
        let scan = KeptScan(
            id: id, pdf: tooBig, drafts: scans, vaultID: session.vault.id, isKept: false,
            hold: ScanHold(id, in: scans.files))
        let model = QuickCaptureModel(session: session, titles: titles, scans: scans)

        model.ask(scan, fromOutside: false)

        #expect(model.pendingScan?.isKept == false)
        guard case .failed(let message)? = model.scanFailure else {
            Issue.record("no reason is said")
            return
        }
        #expect(message.contains("50"))
    }
}
