import Foundation
import WebKit

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Why a note could not be exported.
public enum PreviewExportError: Error, Equatable, LocalizedError {
    /// The page did not give its content.
    case noContent
    /// The print operation did not produce a file (the user cancelled or the folder is not writable).
    case printFailed
    /// The document would be larger than the export may write (`DocxLimits.maxPackageBytes`).
    case tooLarge

    public var errorDescription: String? {
        self == .tooLarge
            ? NSLocalizedString("docx.tooLarge", bundle: .module, comment: "The note is too large for the Word export")
            : nil
    }
}

/// Exports a note the way the preview shows it (docs/04): HTML in one file, PDF and printing. It owns a web view of
/// its own with the same page, the same theme and the same vault as the preview, so that the window of the
/// app keeps showing what it showed, and the export looks like the preview whatever the mode of the window.
@MainActor
public final class PreviewExporter {
    /// Width of the text on a page, in points (A4 less margins), so that the layout is the one of a page.
    static let pageMargin: CGFloat = 54

    public let controller: PreviewController
    /// How many bytes of images go into an exported HTML file (decrypted ones count while they are collected).
    var imageBudget = 25_000_000
    /// The hard limits of the Word export (`docx(title:)`).
    var docxLimits = DocxLimits()
    #if os(macOS)
    var window: ExportWindow?
    #endif

    /// - Parameters:
    ///   - environment: links and embedded notes of the host (what the preview of the note has).
    ///   - theme: the CSS variables of the app theme.
    ///   - colorScheme: light or dark rendering; paper wants light.
    public init(
        vaultRoot: URL?, environment: PreviewEnvironment, theme: PreviewTheme, colorScheme: PreviewColorScheme
    ) {
        controller = PreviewController(vaultRoot: vaultRoot)
        controller.environment = environment
        controller.setTheme(theme, colorScheme: colorScheme)
        #if os(macOS)
        // the page is laid out only in a view of some size that sits in a window
        let size = NSSize(width: 595, height: 842)
        let window = ExportWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [], backing: .buffered, defer: false)
        window.contentView = controller.webView
        controller.webView.frame = NSRect(origin: .zero, size: size)
        self.window = window
        #else
        attachToWindow()
        #endif
    }

    #if os(iOS)
    isolated deinit {
        controller.webView.removeFromSuperview()
    }
    #endif

    /// Renders `text` as the note `notePath` and waits until the page is finished (diagrams and formulas too).
    ///
    /// - Parameter forPaper: the page becomes a PDF or is printed; its pictures are not shown on the screen.
    public func load(text: String, notePath: String, forPaper: Bool = false) async throws {
        if forPaper { try await preparePicturesForPaper() }
        try await controller.renderNow(text: text, notePath: notePath)
        _ = try await controller.callJS(
            "await Promise.race([window.note62.whenIdle(), new Promise((r) => setTimeout(r, 15000))]); return true")
        if forPaper { try await settlePictures() }
    }

    // MARK: HTML

    /// One self-contained HTML file: the content of the page with the stylesheet and the theme inline, images of the
    /// vault as `data:` URIs and diagrams as the SVG the page has drawn. No script.
    public func html(title: String) async throws -> String {
        let value = try await controller.callJS(
            """
            const root = document.documentElement;
            return {
              content: document.getElementById('content').innerHTML,
              style: root.getAttribute('style') || '',
              theme: root.dataset.theme || '',
              lang: root.getAttribute('lang') || ''
            };
            """)
        guard let page = value as? [String: Any], let content = page["content"] as? String else {
            throw PreviewExportError.noContent
        }
        let css = Self.stylesheet(root: controller.schemeHandler.appRoot, usesMath: content.contains("class=\"katex"))
        let protectedFiles = await protectedImages(in: content, budget: imageBudget)
        let parts = PageParts(
            title: title,
            content: Self.withoutVaultLinks(
                Self.withoutViewButtons(
                    Self.inlineImages(
                        in: content, vaultRoot: controller.vaultRoot, limit: imageBudget, protectedFiles: protectedFiles
                    ))),
            css: css, themeCSS: controller.theme.customCSS, rootStyle: page["style"] as? String ?? "",
            theme: page["theme"] as? String ?? "",
            language: page["lang"] as? String ?? "")
        return Self.standalone(parts)
    }

    /// What goes into the exported document.
    struct PageParts {
        var title: String
        var content: String
        var css: String
        /// The custom CSS of the theme (`preview.css`): after the stylesheet and the print rules.
        var themeCSS: String = ""
        var rootStyle: String
        var theme: String
        var language: String
    }

    /// Assembles the document. Attribute values are escaped, so a theme or a title cannot break out of them.
    nonisolated static func standalone(_ parts: PageParts) -> String {
        var attributes = ""
        if !parts.language.isEmpty { attributes += " lang=\"\(escape(parts.language))\"" }
        if !parts.theme.isEmpty { attributes += " data-theme=\"\(escape(parts.theme))\"" }
        if !parts.rootStyle.isEmpty { attributes += " style=\"\(escape(parts.rootStyle))\"" }
        return """
            <!doctype html>
            <html\(attributes)>
            <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width, initial-scale=1">
            <meta name="color-scheme" content="light dark">
            \(themePolicy(parts.themeCSS, content: parts.content))<title>\(escape(parts.title))</title>
            <style>
            \(parts.css.replacingOccurrences(of: "</style", with: "<\\/style", options: .caseInsensitive))
            \(printStyle)
            </style>
            \(themeStyle(parts.themeCSS))</head>
            <body>
            <main id="content">
            \(parts.content)
            </main>
            </body>
            </html>
            """
    }

    /// The custom CSS of the theme as its own `<style>` element, after the stylesheet and the print rules, so it can
    /// override them. Empty text gives nothing. `</style` cannot appear in it (it is escaped here as well).
    nonisolated static func themeStyle(_ css: String) -> String {
        guard !css.isEmpty else { return "" }
        let safe = css.replacingOccurrences(of: "</style", with: "<\\/style", options: .caseInsensitive)
        return "<style id=\"\(PreviewController.customStyleID)\">\n\(safe)\n</style>\n"
    }

    /// With custom CSS the file carries a Content-Security-Policy of its own, so the CSS cannot load a style sheet,
    /// a font or a script from the network when the file is opened elsewhere (`@import`, `url()`); images are
    /// the `data:` URIs of the export and the exact remote pictures the note itself links (never a host or scheme
    /// wildcard, so the CSS cannot request any other URL).
    nonisolated static func themePolicy(_ css: String, content: String = "") -> String {
        guard !css.isEmpty else { return "" }
        var sources = ["data:"]
        // innerHTML writes `&` in an attribute as `&amp;`; the source is decoded, and one that still has a
        // character a policy cannot carry (another entity, `;`, `,`, a quote, a space) is left out
        let pattern = try? NSRegularExpression(pattern: #"<img\b[^>]*?\ssrc="(https?://[^"]+)""#)
        for match in pattern?.matches(in: content, range: NSRange(content.startIndex..., in: content)) ?? [] {
            guard let range = Range(match.range(at: 1), in: content) else { continue }
            let source = content[range].replacingOccurrences(of: "&amp;", with: "&")
            let unsafe = source.contains { ";,'\"<> \t\n".contains($0) }
            if !unsafe, !sources.contains(source) { sources.append(source) }
        }
        let images = escape(sources.joined(separator: " "))
        let policy = "default-src 'none'; style-src 'unsafe-inline'; img-src \(images); font-src data:"
        return "<meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\">\n"
    }

    /// Page breaks for printing and PDF: not inside a code block, a table, a picture, not right after a heading.
    nonisolated static let printStyle = """
        @media print {
          pre, blockquote, table, tr, img, svg, figure, .callout { break-inside: avoid; }
          h1, h2, h3, h4, h5, h6 { break-after: avoid; }
          body { -webkit-print-color-adjust: exact; print-color-adjust: exact; }
        }
        """

    nonisolated static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// The stylesheet of the page. The fonts of formulas are written into it only for a note that has formulas
    /// (they are large), the rest of the `@font-face` rules goes away.
    nonisolated static func stylesheet(root: URL, usesMath: Bool) -> String {
        guard var css = try? String(contentsOf: root.appendingPathComponent("preview.css"), encoding: .utf8) else {
            return ""
        }
        guard usesMath else {
            return css.replacingOccurrences(of: #"@font-face\{[^}]*\}"#, with: "", options: .regularExpression)
        }
        let pattern = try? NSRegularExpression(pattern: #"url\("\./assets/([A-Za-z0-9_.-]+\.woff2)"\)"#)
        let matches = pattern?.matches(in: css, range: NSRange(css.startIndex..., in: css)) ?? []
        for match in matches.reversed() {
            guard let whole = Range(match.range, in: css), let name = Range(match.range(at: 1), in: css),
                let data = try? Data(contentsOf: root.appendingPathComponent("assets/" + css[name]))
            else { continue }
            css.replaceSubrange(whole, with: "url(\"data:font/woff2;base64,\(data.base64EncodedString())\")")
        }
        return css
    }

    /// Links to notes and attachments of the vault (`<a href="note62://vault/…">`) mean nothing outside the app: the
    /// link text stays, the address goes.
    nonisolated static func withoutVaultLinks(_ html: String) -> String {
        html.replacingOccurrences(of: #"\shref="note62://vault/[^"]*""#, with: "", options: .regularExpression)
    }

    /// The button that opens a ```` ```view ```` block in the window does nothing in a file.
    nonisolated static func withoutViewButtons(_ html: String) -> String {
        html.replacingOccurrences(
            of: #"<button type="button" class="view-open">[^<]*</button>"#, with: "", options: .regularExpression)
    }

    /// Images of the vault (`note62://vault/…`) become `data:` URIs. Only files the preview itself would serve
    /// are read (nothing outside the vault, nothing hidden); an image that cannot be read keeps its address.
    /// `protectedFiles` holds what the host decrypted for the protected attachments of the page (by address).
    nonisolated static func inlineImages(
        in html: String, vaultRoot: URL?, limit: Int = 25_000_000,
        protectedFiles: [String: (bytes: Data, mime: String)] = [:]
    ) -> String {
        guard let vaultRoot,
            let pattern = try? NSRegularExpression(pattern: #"(\ssrc=)"(note62://vault/[^"]*)""#)
        else { return html }
        var result = html
        var total = 0
        var cache: [String: String] = [:]
        let matches = pattern.matches(in: html, range: NSRange(html.startIndex..., in: html))
        for match in matches.reversed() {
            guard let whole = Range(match.range, in: result), let attribute = Range(match.range(at: 1), in: result),
                let address = Range(match.range(at: 2), in: result)
            else { continue }
            let text = String(result[address]).replacingOccurrences(of: "&amp;", with: "&")
            var uri = cache[text]
            let file = uri == nil ? vaultFile(text, root: vaultRoot) ?? protectedFiles[text] : nil
            if let data = file, total + data.bytes.count <= limit {
                total += data.bytes.count
                uri = "data:\(data.mime);base64,\(data.bytes.base64EncodedString())"
                cache[text] = uri
            }
            guard let uri else { continue }
            result.replaceSubrange(whole, with: "\(result[attribute])\"\(uri)\"")
        }
        return result
    }

    /// The protected attachments (`photo.jpg` stored as `photo.jpg.n62lock`) the page shows, decrypted by the host in
    /// memory: only what the preview itself may show (a locked session gives nothing, and the address stays).
    func protectedImages(in html: String, budget: Int) async -> [String: (bytes: Data, mime: String)] {
        guard let vaultRoot = controller.vaultRoot, let loader = controller.protectedResourceLoader,
            let pattern = try? NSRegularExpression(pattern: #"\ssrc="(note62://vault/[^"]*)""#)
        else { return [:] }
        var result: [String: (bytes: Data, mime: String)] = [:]
        var total = 0  // what is held; an image that does not fit the budget is dropped at once, not collected
        let appRoot = controller.schemeHandler.appRoot
        for match in pattern.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(match.range(at: 1), in: html) else { continue }
            let address = String(html[range]).replacingOccurrences(of: "&amp;", with: "&")
            guard result[address] == nil, let url = URL(string: address),
                case .protected(let path) = PreviewSchemeHandler.resolve(
                    url: url, appRoot: appRoot, vaultRoot: vaultRoot),
                case .data(let bytes) = await loader(path), total + bytes.count <= budget
            else { continue }
            total += bytes.count
            let plain = String(path.dropLast(protectedAttachmentSuffix.count))
            var mime = PreviewSchemeHandler.mimeType(for: URL(fileURLWithPath: "/" + plain))
            // No extension: the type comes from the first bytes.
            if mime == "application/octet-stream", let sniffed = Self.imageMime(of: bytes) { mime = sniffed }
            result[address] = (bytes, mime)
        }
        return result
    }

    /// The type of an image by its first bytes (an attachment without an extension has no name to tell it by).
    nonisolated static func imageMime(of data: Data) -> String? {
        let head = [UInt8](data.prefix(12))
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if head.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if head.starts(with: Array("GIF8".utf8)) { return "image/gif" }
        if head.count == 12, head.starts(with: Array("RIFF".utf8)), Array(head[8...]) == Array("WEBP".utf8) {
            return "image/webp"
        }
        return nil
    }

    /// The file `note62://vault/…` points to, when the preview itself would serve it.
    nonisolated static let maxFileBytes = 100_000_000

    nonisolated static func vaultFile(_ address: String, root: URL) -> (bytes: Data, mime: String)? {
        guard let url = URL(string: address),
            case .file(let file) = PreviewSchemeHandler.resolve(url: url, appRoot: root, vaultRoot: root),
            // a file larger than anything the export may hold is not read at all
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
            values.isRegularFile == true,  // a named pipe or a device would block the read
            (values.fileSize ?? 0) <= maxFileBytes,
            let bytes = try? Data(contentsOf: file)
        else { return nil }
        return (bytes, PreviewSchemeHandler.mimeType(for: file))
    }

    #if os(macOS)
    // MARK: PDF and printing

    /// The print setup of a page: A4 or the system default paper, with margins, one column.
    private func printInfo() -> NSPrintInfo {
        let info = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo()
        info.topMargin = Self.pageMargin
        info.bottomMargin = Self.pageMargin
        info.leftMargin = Self.pageMargin
        info.rightMargin = Self.pageMargin
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        return info
    }

    /// The print operation of the loaded note, for the print panel of the window (⌘P).
    public func printOperation(title: String) -> NSPrintOperation {
        let info = printInfo()
        sizeWebView(for: info)
        stopDrawing()
        let operation = controller.webView.printOperation(with: info)
        operation.jobTitle = title
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        return operation
    }

    /// The width of the page is the width the text is laid out in.
    private func sizeWebView(for info: NSPrintInfo) {
        let width = info.paperSize.width - info.leftMargin - info.rightMargin
        let height = info.paperSize.height - info.topMargin - info.bottomMargin
        controller.webView.frame = NSRect(x: 0, y: 0, width: width, height: height)
    }

    /// See ``ExportWindow``.
    private func stopDrawing() {
        window?.isPrinting = true
        (controller.webView as? PreviewWebView)?.isPrinting = true
    }

    /// Writes the loaded note as a paginated PDF file at `url`.
    public func writePDF(to url: URL, title: String) async throws {
        let info = printInfo()
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        sizeWebView(for: info)
        stopDrawing()
        let operation = controller.webView.printOperation(with: info)
        operation.jobTitle = title
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        guard let window else { throw PreviewExportError.printFailed }
        let finished = await PrintRunner.run(operation, in: window)
        guard finished, FileManager.default.fileExists(atPath: url.path) else { throw PreviewExportError.printFailed }
    }
    #endif
}

#if os(macOS)
/// The window of an exporter, never on the screen. AppKit prints on a thread of its own; there and in a timer on the
/// main thread `WKPrintingView` draws the web view, and AppKit draws the window. All of them count the views they go
/// through in the same place, and AppKit ends the app when the count is wrong. Nobody sees the window, so neither it nor
/// the web view (``PreviewWebView``) is drawn from the first print on.
final class ExportWindow: NSWindow {
    var isPrinting = false

    override func displayIfNeeded() {
        if !isPrinting { super.displayIfNeeded() }
    }
}

/// Runs a print operation without panels and reports when it is done (the web view prints asynchronously, so
/// a plain `run()` would block the page that has to produce the pages). AppKit calls back on the thread that
/// prints, so the class is not bound to the main actor; it only resumes the continuation, once.
private final class PrintRunner: NSObject, @unchecked Sendable {
    private var continuation: CheckedContinuation<Bool, Never>?
    private var retain: PrintRunner?

    @MainActor static func run(_ operation: NSPrintOperation, in window: NSWindow) async -> Bool {
        let runner = PrintRunner()
        runner.retain = runner
        return await withCheckedContinuation { continuation in
            runner.continuation = continuation
            operation.runModal(
                for: window, delegate: runner,
                didRun: #selector(PrintRunner.didRun(_:success:contextInfo:)),
                contextInfo: nil)
        }
    }

    @objc func didRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        continuation?.resume(returning: success)
        continuation = nil
        retain = nil
    }
}
#endif
