import CoreGraphics
import Foundation
import PDFKit

/// Writes the pages of several PDF files into one, file after file. The pages go to the disk as they are added. Core
/// Graphics keeps the compressed pictures until the file is complete, so the memory grows by about the size of the
/// file, never by decoded pictures.
///
/// Web and mail links stay; a link into the vault means nothing outside the app and goes, as in an exported HTML file.
public final class PDFFileJoiner {
    private let url: URL
    private let context: CGContext
    private var pages = 0

    public init(url: URL, title: String) throws {
        let information = [kCGPDFContextTitle: title] as CFDictionary
        guard let context = CGContext(url as CFURL, mediaBox: nil, information) else {
            throw PreviewExportError.printFailed
        }
        self.url = url
        self.context = context
    }

    /// Adds all pages of `file`.
    public func append(_ file: URL) throws {
        guard let document = PDFDocument(url: file), !document.isLocked, document.pageCount > 0 else {
            throw PreviewExportError.printFailed
        }
        for index in 0..<document.pageCount {
            try autoreleasepool {
                guard let page = document.page(at: index), let source = page.pageRef else {
                    throw PreviewExportError.printFailed
                }
                var box = source.getBoxRect(.mediaBox)
                context.beginPage(mediaBox: &box)
                context.drawPDFPage(source)
                for annotation in page.annotations {
                    guard let link = annotation.url, ["http", "https", "mailto"].contains(link.scheme?.lowercased())
                    else { continue }
                    context.setURL(link as CFURL, for: annotation.bounds)
                }
                context.endPage()
                pages += 1
            }
        }
    }

    /// Completes the file. Core Graphics reports no failed write (a full disk), so the file is read back.
    public func finish() throws {
        context.closePDF()
        guard pages > 0, PDFDocument(url: url)?.pageCount == pages else { throw PreviewExportError.printFailed }
    }
}
