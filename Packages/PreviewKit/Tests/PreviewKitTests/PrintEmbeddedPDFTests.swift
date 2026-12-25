import CoreGraphics
import Foundation
import Testing

@testable import PreviewKit

/// An embedded PDF in a printed note (#1098): the frame would be cut, so a line with the name of the file and its
/// number of pages is printed in its place.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct PrintEmbeddedPDFTests {
    /// A PDF of `pages` empty pages.
    static func pdf(pages: Int) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
            let context = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { return Data() }
        for _ in 0..<pages {
            context.beginPDFPage(nil)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private func exporter(vault: URL, links: [String: PreviewLinkTarget]) -> PreviewExporter {
        PreviewExporter(
            vaultRoot: vault, environment: PreviewEnvironment(links: links), theme: PreviewTheme(),
            colorScheme: .light)
    }

    private func vault() throws -> URL {
        let vault = FileManager.default.temporaryDirectory.appendingPathComponent("note62-print-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: vault.appendingPathComponent("attachments"), withIntermediateDirectories: true)
        return vault
    }

    private func content(_ exporter: PreviewExporter) async throws -> String {
        try await exporter.controller.callJS("return document.getElementById('content').innerHTML") as? String ?? ""
    }

    @Test func anEmbeddedPDFIsPrintedAsOneLineWithItsNameAndPages() async throws {
        let vault = try vault()
        defer { try? FileManager.default.removeItem(at: vault) }
        try Self.pdf(pages: 3).write(to: vault.appendingPathComponent("attachments/report.pdf"))
        let exporter = exporter(
            vault: vault, links: ["report.pdf": PreviewLinkTarget(path: "attachments/report.pdf")])

        try await exporter.loadForPrinting(text: "before\n\n![[report.pdf]]\n\nafter\n", notePath: "N.md")

        let html = try await content(exporter)
        #expect(!html.contains("<iframe"), "\(html)")
        #expect(!html.contains("embed-pdf\""), "\(html)")
        let line =
            try await exporter.controller.callJS(
                "return document.querySelector('.embed-pdf-name')?.textContent ?? ''") as? String
        #expect(line?.hasPrefix("report.pdf (3 ") == true, "\(line ?? "nil")")
        #expect(html.contains("before") && html.contains("after"))
    }

    @Test func aProtectedPDFIsNamedWithoutTheSuffixAndCountedFromTheDecryptedBytes() async throws {
        let vault = try vault()
        defer { try? FileManager.default.removeItem(at: vault) }
        try Data("cipher".utf8).write(to: vault.appendingPathComponent("attachments/secret.pdf.n62lock"))
        let exporter = exporter(
            vault: vault, links: ["secret.pdf": PreviewLinkTarget(path: "attachments/secret.pdf")])
        let plain = Self.pdf(pages: 2)
        exporter.controller.protectedResourceLoader = { _ in .data(plain) }

        try await exporter.loadForPrinting(text: "![[secret.pdf]]\n", notePath: "N.md")

        let line =
            try await exporter.controller.callJS(
                "return document.querySelector('.embed-pdf-name')?.textContent ?? ''") as? String
        #expect(line?.hasPrefix("secret.pdf (2 ") == true, "\(line ?? "nil")")
    }

    @Test func aPDFWhosePagesCannotBeCountedIsPrintedByNameOnly() async throws {
        let vault = try vault()
        defer { try? FileManager.default.removeItem(at: vault) }
        try Data("not a pdf".utf8).write(to: vault.appendingPathComponent("attachments/broken.pdf"))
        let exporter = exporter(
            vault: vault, links: ["broken.pdf": PreviewLinkTarget(path: "attachments/broken.pdf")])

        try await exporter.loadForPrinting(text: "![[broken.pdf]]\n", notePath: "N.md")

        let line =
            try await exporter.controller.callJS(
                "return document.querySelector('.embed-pdf-name')?.textContent ?? ''") as? String
        #expect(line == "broken.pdf")
    }

    @Test func thePlainLoadKeepsTheFrame() async throws {
        let vault = try vault()
        defer { try? FileManager.default.removeItem(at: vault) }
        try Self.pdf(pages: 1).write(to: vault.appendingPathComponent("attachments/report.pdf"))
        let exporter = exporter(
            vault: vault, links: ["report.pdf": PreviewLinkTarget(path: "attachments/report.pdf")])

        try await exporter.load(text: "![[report.pdf]]\n", notePath: "N.md")

        #expect(try await content(exporter).contains("<iframe"))
    }
}
