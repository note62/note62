import Foundation

/// The PDF of confirmed pages, kept on the device for a vault that may not be open yet (``ScanDrafts``). It is out
/// of the reach of the recovery until it is asked about or released.
public struct KeptScan: Sendable {
    let id: UUID
    let pdf: Data
    let drafts: ScanDrafts
    public let vaultID: UUID
    /// The PDF is on the disk; else memory has the only copy.
    public let isKept: Bool
    let hold: ScanHold

    /// Makes the PDF of `pages` (JPEG data) and keeps it; `nil` when there is none to make.
    @MainActor
    public static func keep(_ pages: [Data], vaultID: UUID, applicationSupport: URL) async -> KeptScan? {
        let pages = pages.filter { !$0.isEmpty }
        guard !pages.isEmpty, let pdf = await OffMain.job({ ScanPDF.make(from: pages) }).value else { return nil }
        let id = UUID()
        let drafts = ScanDrafts(applicationSupport: applicationSupport, vaultID: vaultID)
        let hold = ScanHold(id, in: drafts.files)
        let isKept = drafts.files.keep(pdf, id: id)
        return KeptScan(id: id, pdf: pdf, drafts: drafts, vaultID: vaultID, isKept: isKept, hold: hold)
    }

    /// Nobody will ask about it now: the recovery stores it.
    @MainActor
    public func release() { drafts.files.release(id) }
}
