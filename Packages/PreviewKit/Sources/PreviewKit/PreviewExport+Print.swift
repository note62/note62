import Foundation
import PDFKit

extension PreviewExporter {
    /// ``load(text:notePath:)`` for paper (#1098): the frame of an embedded PDF would print cut off, so a line with
    /// the name of the file and its number of pages stands in its place. The pages of the PDF are not added.
    public func loadForPrinting(text: String, notePath: String) async throws {
        try await load(text: text, notePath: notePath, forPaper: true)
        // Only placeholders that got a frame: the address of those was checked by the page.
        let found =
            try await controller.callJS(
                """
                const found = [];
                for (const el of document.querySelectorAll('#content .embed-pdf')) {
                  const frame = el.querySelector(':scope > iframe.pdf-frame');
                  if (!frame) continue;
                  el.dataset.printIndex = String(found.length);
                  found.push({ src: frame.getAttribute('src') || '', path: el.dataset.path || '' });
                }
                return found;
                """) as? [[String: String]] ?? []
        guard !found.isEmpty else { return }
        var lines: [String] = []
        for embed in found {
            let pages = await pageCount(of: embed["src"] ?? "")
            lines.append(Self.printLine(path: embed["path"] ?? "", pages: pages))
        }
        _ = try await controller.callJS(
            """
            for (const el of document.querySelectorAll('#content .embed-pdf[data-print-index]')) {
              const line = document.createElement('p');
              line.className = 'embed-pdf-name';
              line.textContent = lines[Number(el.dataset.printIndex)];
              el.replaceWith(line);
            }
            return true;
            """, arguments: ["lines": lines])
    }

    /// The pages of the PDF at a `note62://vault` address; `nil` when they cannot be told (a locked session, a
    /// PDF with a password, a damaged file).
    private func pageCount(of address: String) async -> Int? {
        guard let root = controller.vaultRoot, let url = URL(string: address) else { return nil }
        let document: PDFDocument?
        switch PreviewSchemeHandler.resolve(url: url, appRoot: controller.schemeHandler.appRoot, vaultRoot: root) {
        case .file(let file):
            document = PDFDocument(url: file)
        case .protected(let path):
            guard let loader = controller.protectedResourceLoader, case .data(let bytes) = await loader(path)
            else { return nil }
            document = PDFDocument(data: bytes)
        case .forbidden, .notFound:
            return nil
        }
        guard let document, !document.isLocked, document.pageCount > 0 else { return nil }
        return document.pageCount
    }

    nonisolated static func printLine(path: String, pages: Int?) -> String {
        var name = (path as NSString).lastPathComponent
        if name.lowercased().hasSuffix(protectedAttachmentSuffix) {
            name = String(name.dropLast(protectedAttachmentSuffix.count))
        }
        guard let pages else { return name }
        // Czech has three forms; English uses the same keys.
        let format =
            switch pages {
            case 1: NSLocalizedString("print.pdfPages.one", bundle: .module, comment: "pages of an embedded PDF")
            case 2...4: NSLocalizedString("print.pdfPages.few", bundle: .module, comment: "pages of an embedded PDF")
            default: NSLocalizedString("print.pdfPages.other", bundle: .module, comment: "pages of an embedded PDF")
            }
        return "\(name) (\(String(format: format, pages)))"
    }
}
