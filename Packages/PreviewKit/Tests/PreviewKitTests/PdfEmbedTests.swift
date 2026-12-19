import CoreGraphics
import Foundation
import Testing
import WebKit

@testable import PreviewKit

/// Embedded PDF (`![[doc.pdf]]`, issue #831): the frame must be allowed to run the PDF viewer.
/// A sandboxed document (iframe `sandbox` attribute or a `sandbox` CSP in the response) has the plug-in flag off, and
/// WebKit then shows an empty frame instead of the PDF.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct PdfEmbedTests {
    /// A one-page PDF whose page is filled with solid black, so any rendering of it shows up as dark pixels.
    static func blackPagePDF() -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
            let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { return Data() }
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(box)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    #if os(macOS)
    /// The share of dark pixels in a snapshot of the middle of the frame (where the page is, whatever the zoom).
    static func darkShare(of harness: PageHarness) async -> Double {
        let rect =
            await harness.js(
                "const r = document.querySelector('iframe').getBoundingClientRect(); return [r.left, r.top, r.width, r.height]"
            ) as? [Double] ?? []
        guard rect.count == 4 else { return -1 }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = CGRect(
            x: rect[0] + rect[2] / 2 - 50, y: rect[1] + rect[3] / 2 - 50, width: 100, height: 100)
        configuration.snapshotWidth = 100
        guard let image = try? await harness.controller.webView.takeSnapshot(configuration: configuration),
            let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return -1 }
        var pixels = [UInt8](repeating: 255, count: 100 * 100 * 4)
        guard
            let context = CGContext(
                data: &pixels, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 400,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return -1 }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: 100, height: 100))
        var dark = 0
        for index in stride(from: 0, to: pixels.count, by: 4) where pixels[index] < 60 && pixels[index + 1] < 60 {
            dark += 1
        }
        return Double(dark) / 10_000
    }

    @Test func embeddedPDFIsRenderedByWebKit() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        try Self.blackPagePDF().write(to: harness.vault.appendingPathComponent("attachments/doc.pdf"))
        harness.controller.environment = PreviewEnvironment(links: [
            "doc.pdf": PreviewLinkTarget(path: "attachments/doc.pdf")
        ])
        try await harness.render("![[doc.pdf]]\n", note: "F.md")
        await harness.sleep(3)
        let share = await Self.darkShare(of: harness)
        #expect(share > 0.5, "the PDF page is not drawn in the frame (dark share \(share))")
    }
    #endif

    @Test func pdfResponseIsNotSandboxedButStillNoScript() {
        let response = PreviewSchemeHandler.vaultResponse(for: URL(fileURLWithPath: "/v/doc.PDF"))
        let policy = response.headers["Content-Security-Policy"] ?? ""
        #expect(response.mime == "application/pdf")
        #expect(!policy.contains("sandbox"), "a sandboxed response switches the PDF viewer off: \(policy)")
        #expect(!policy.contains("default-src") && !policy.contains("object-src"), "\(policy)")
        #expect(policy.contains("script-src 'none'"), "\(policy)")
    }

    @Test func pdfFrameHasNoSandboxAttribute() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        harness.controller.environment = PreviewEnvironment(links: [
            "doc.pdf": PreviewLinkTarget(path: "attachments/doc.pdf")
        ])
        try await harness.render("![[doc.pdf]]\n", note: "F.md")
        let hasSandbox =
            await harness.js("return document.querySelector('iframe').hasAttribute('sandbox')") as? Bool
        #expect(hasSandbox == false)
    }
}
