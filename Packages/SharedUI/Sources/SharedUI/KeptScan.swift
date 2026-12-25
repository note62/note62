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

/// The scans that wait for their vault. One whose pages are not on the disk is never given up: memory has the only
/// copy.
public struct KeptScans: Sendable {
    public enum Step: Sendable {
        /// Ask where this one goes now.
        case ask(KeptScan)
        /// Another vault is open: the pages are on the disk and are stored when their vault opens.
        case leftForLater
        /// Another vault is open and the pages are in memory only: they stay here.
        case stuck
        case wait
    }

    private var scans: [KeptScan] = []

    public init() {}

    public var isEmpty: Bool { scans.isEmpty }
    public var count: Int { scans.count }

    public mutating func add(_ scan: KeptScan) { scans.append(scan) }

    /// What happens next with the vault `vaultID` open; `canAsk`: no other question is open. The pages of this
    /// vault come first, so pages that are stuck for another one do not stand in their way.
    @MainActor
    public mutating func next(vaultID: UUID?, canAsk: Bool) -> Step {
        if let index = scans.firstIndex(where: { $0.vaultID == vaultID }) {
            return canAsk ? .ask(scans.remove(at: index)) : .wait
        }
        if let index = scans.firstIndex(where: \.isKept) {
            scans.remove(at: index).release()
            return .leftForLater
        }
        return scans.isEmpty ? .wait : .stuck
    }
}
