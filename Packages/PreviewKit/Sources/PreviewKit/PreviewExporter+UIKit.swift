#if os(iOS)
import UIKit
import WebKit

/// PDF and printing on iOS: the print formatter of the web view, paginated on the paper of the region (docs/04).
extension PreviewExporter {
    /// The page is laid out and snapshotted only inside a window; it goes behind everything, so it is never seen.
    func attachToWindow() {
        let view = controller.webView
        view.frame = CGRect(x: 0, y: 0, width: 595, height: 842)
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows)
        (windows.first(where: \.isKeyWindow) ?? windows.first)?.insertSubview(view, at: 0)
    }

    /// The formatter of the loaded note with the margins of a page, for the print panel.
    public func printFormatter() -> UIViewPrintFormatter {
        let formatter = controller.webView.viewPrintFormatter()
        let margin = Self.pageMargin
        formatter.perPageContentInsets = UIEdgeInsets(top: margin, left: margin, bottom: margin, right: margin)
        return formatter
    }

    /// Writes the loaded note as a paginated PDF file at `url`, on the paper of the current region.
    public func writePDF(to url: URL, title: String) async throws {
        let paper = PaperSize.points(forRegion: Locale.current.region?.identifier)
        let renderer = PageRenderer(paper: paper, margin: Self.pageMargin)
        renderer.addPrintFormatter(controller.webView.viewPrintFormatter(), startingAtPageAt: 0)
        let pages = renderer.numberOfPages
        guard pages > 0 else { throw PreviewExportError.printFailed }
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: pages))
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: title]
        let data = UIGraphicsPDFRenderer(bounds: renderer.paperRect, format: format).pdfData { context in
            for page in 0..<pages {
                context.beginPage()
                renderer.drawPage(at: page, in: context.pdfContextBounds)
            }
        }
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }
}

private final class PageRenderer: UIPrintPageRenderer {
    private let paper: CGRect
    private let printable: CGRect

    init(paper size: CGSize, margin: CGFloat) {
        paper = CGRect(origin: .zero, size: size)
        printable = paper.insetBy(dx: margin, dy: margin)
        super.init()
    }

    override var paperRect: CGRect { paper }
    override var printableRect: CGRect { printable }
}
#endif
