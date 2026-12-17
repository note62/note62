import Foundation

/// The hard limits of the Word export. Whatever a note holds (a table with a million columns, a diagram a
/// million pixels tall, a note of a million nodes), the export allocates a bounded amount: what does not fit is
/// left out and a short text says so in its place. The values are generous for real notes; tests give small ones.
public struct DocxLimits: Sendable, Equatable {
    /// Columns of a table (and the largest `colspan`).
    public var maxColumns = 64
    /// Rows of a table.
    public var maxRows = 10_000
    /// Nodes of the page the extractor reads, and how deep it goes.
    public var maxNodes = 400_000
    public var maxDepth = 64
    /// Pictures in the document.
    public var maxImages = 2_000
    /// The XML of the body, in bytes, and the whole file before it is zipped.
    public var maxBodyBytes = 64_000_000
    public var maxPackageBytes = 256_000_000
    /// One snapshot: pixels on a side and in all (a bitmap takes 4 bytes a pixel), and all snapshots together.
    public var maxSnapshotSide = 12_000
    public var maxSnapshotPixels = 50_000_000
    public var maxTotalSnapshotPixels = 300_000_000
    /// A picture taken from a file, in pixels (it is decoded only to be turned or converted).
    public var maxImagePixels = 100_000_000
    /// What stands in the place of what was left out at the end of the document.
    public var truncationNotice = "(The rest of the note is not in this document: it is too large to export.)"

    /// What stands at the end of the document when a picture was left out (too large, not readable, or not taken).
    public var imageNotice = "(Some pictures are not in this document: they could not be exported.)"

    public init() {}
}
