import Foundation
import VaultKit

/// A scan that waits for the answer where it goes.
public struct PendingScan: Identifiable, Equatable, Sendable {
    public let id: UUID
    let pdf: Data
    public let question: ScanQuestion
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
        // A question that is still open keeps its pages: they are stored later.
        keepScanForLater()
        let id = UUID()
        scans?.files.hold(id)
        scans?.files.keep(pdf, id: id)
        pendingScan = PendingScan(
            id: id, pdf: pdf,
            question: ScanQuestion(
                fromOutside: fromOutside, dailyNotesEnabled: session.dailyNotesEnabled,
                dailyNoteIsProtected: session.dailyNotesEnabled && session.isDailyNoteProtected))
    }

    /// Stores the pending scan. It stays pending, with ``scanFailure``, when it cannot be written.
    public func storeScan(to destination: ScanDestination) async {
        guard let scan = pendingScan, !isSaving else { return }
        isSaving = true
        scanFailure = nil
        defer { isSaving = false }
        do {
            let path = try await session.storeScan(scan.pdf, to: destination, title: titles.scan)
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

    /// Closes the question and leaves the pages for the recovery.
    public func keepScanForLater() {
        guard let scan = pendingScan else { return }
        scans?.files.release(scan.id)
        pendingScan = nil
        scanFailure = nil
    }

    public func dismissStoredScan() { storedScan = nil }
}
