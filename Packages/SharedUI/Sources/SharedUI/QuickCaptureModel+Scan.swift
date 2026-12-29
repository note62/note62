import Foundation
import LockKit
import VaultKit

/// A scan that waits for the answer where it goes.
public struct PendingScan: Identifiable, Equatable, Sendable {
    public let id: UUID
    let pdf: Data
    public let question: ScanQuestion
    /// The pages are on the disk, so the question can be left for later; else memory has the only copy.
    public let isKept: Bool
    let hold: ScanHold?

    public static func == (left: PendingScan, right: PendingScan) -> Bool { left.id == right.id }
}

/// Where the last scan went, for the confirmation with the way to the note.
public struct StoredScan: Equatable, Sendable {
    public let path: String
    /// The name of the note.
    public let name: String
}

extension QuickCaptureModel {
    /// The pages of a scan (JPEG data) were confirmed: they become one PDF, which is kept on the device at once,
    /// and the question where it goes opens.
    public func takeScan(_ pages: [Data], fromOutside: Bool = false) async {
        dismissFailure()
        let pages = pages.filter { !$0.isEmpty }
        guard !pages.isEmpty else { return report(QuickCaptureError.empty) }
        guard let pdf = await OffMain.job({ ScanPDF.make(from: pages) }).value else {
            return report(String(localized: "The scan could not be turned into a PDF."))
        }
        let id = UUID()
        let hold = scans.map { ScanHold(id, in: $0.files) }
        let isKept = scans.map { session.sealKeptScan(pdf, id: id, in: $0) } ?? false
        ask(id: id, pdf: pdf, isKept: isKept, hold: hold, fromOutside: fromOutside)
    }

    /// Asks where a scan goes that was kept before the vault was ready.
    public func ask(_ scan: KeptScan, fromOutside: Bool) {
        // Not over the only copy on screen: these pages are on the disk and are stored later.
        if holdsOnlyCopy, scan.isKept { return scan.release() }
        // It was kept without the vault: now it is known whether it may wait readable.
        if scan.isKept, session.sealsKeptScans { session.sealKeptScan(scan.pdf, id: scan.id, in: scan.drafts) }
        ask(id: scan.id, pdf: scan.pdf, isKept: scan.isKept, hold: scan.hold, fromOutside: fromOutside)
    }

    /// The pages of the open question are in memory only.
    private var holdsOnlyCopy: Bool { pendingScan.map { !$0.isKept } ?? false }

    private func ask(id: UUID, pdf: Data, isKept: Bool, hold: ScanHold?, fromOutside: Bool) {
        // The only copy on screen stays there; pages that are on the disk are stored later.
        if holdsOnlyCopy, isKept {
            scans?.files.release(id)
            return
        }
        // A question that is still open keeps its pages: they are stored later.
        keepScanForLater()
        pendingScan = PendingScan(
            id: id, pdf: pdf,
            question: ScanQuestion(
                fromOutside: fromOutside, dailyNotesEnabled: session.dailyNotesEnabled,
                dailyNoteIsProtected: session.dailyNotesEnabled && session.isDailyNoteProtected),
            isKept: isKept, hold: hold)
        // The pages are in memory only, and the question says why.
        if !isKept, session.sealsKeptScans, pdf.count > LockedAttachment.maximumPlainSize {
            scanFailure = .failed(message: String(localized: "A protected attachment can be at most 50 MB."))
        }
    }

    /// Stores the pending scan. It stays pending, with ``scanFailure``, when it cannot be written.
    public func storeScan(to destination: ScanDestination) async {
        guard let scan = pendingScan, !isSaving else { return }
        isSaving = true
        scanFailure = nil
        defer { isSaving = false }
        do {
            // The app may end between the note and the removal of the pages: they are not stored twice then.
            let path = try await session.storeScan(scan.pdf, to: destination, title: titles.scan) { folder in
                scans?.files.markStoring(scan.pdf, id: scan.id, inFolder: folder)
            }
            scans?.files.discard(id: scan.id)
            scans?.files.release(scan.id)
            pendingScan = nil
            storedScan = StoredScan(path: path, name: LockedNoteName.stem(VaultPath.name(of: path)))
        } catch {
            scanFailure = error as? QuickCaptureError ?? .failed(message: error.localizedDescription)
        }
    }

    /// The user gave the pages up.
    public func discardScan() {
        guard let scan = pendingScan else { return }
        scans?.files.discard(id: scan.id)
        scans?.files.release(scan.id)
        pendingScan = nil
        scanFailure = nil
    }

    /// Closes the question and leaves the pages for the recovery. Nothing happens to pages that are not on the disk.
    public func keepScanForLater() {
        guard let scan = pendingScan, scan.isKept else { return }
        // The Inbox may have been protected while the question was open.
        if let scans, session.sealsKeptScans { session.sealKeptScan(scan.pdf, id: scan.id, in: scans) }
        scans?.files.release(scan.id)
        pendingScan = nil
        scanFailure = nil
    }

    public func dismissStoredScan() { storedScan = nil }
}
