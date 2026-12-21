import Foundation
import Testing

@testable import PreviewKit
@testable import SharedUI

/// The preview of a realistic file from outside the vault (issue #1022): Czech and Arabic lines mixed (right to
/// left), links, inline HTML, a table, a quote, a collapsed block and a diagram, long enough to scroll. It must be on
/// the page and shown on the first display and after a note of the vault, never an empty page.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct ExternalFileRealisticPreviewTests {
    static let endMarker = "KonecSouboruEndOfFile"

    /// About 60 KB of mixed text; the last line is the marker the test looks for.
    static let text: String = {
        var parts = ["# Poznámka o projektu – ملاحظة المشروع\n"]
        for index in 1...120 {
            parts.append(
                """
                ## Část \(index) – القسم \(index)

                Český odstavec číslo \(index) s [odkazem](https://example.com/\(index)) a **tučným** textem.

                مرحبا بكم في القسم \(index). هذا نص عربي يشرح الفكرة الأساسية مع كلمة English في المنتصف.

                - položka \(index)
                - العنصر \(index)
                - <span style="color: #c00">HTML \(index)</span>

                > اقتباس \(index)
                > a český řádek \(index)

                """)
        }
        parts.append(
            """
            | Sloupec | العمود |
            | --- | --- |
            | hodnota | قيمة |

            <details><summary>Více</summary>

            Skrytý text a نص مخفي.

            </details>

            ```mermaid
            graph TD; A-->B;
            ```

            \(endMarker)
            """)
        return parts.joined(separator: "\n")
    }()

    private func pageText(_ host: PreviewHost) async -> String {
        let value = try? await host.controller.callJS("return document.body.innerText")
        return value as? String ?? ""
    }

    private func shows(_ marker: String, in host: PreviewHost) async -> Bool {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if host.controller.isReady, host.controller.isRevealed, await pageText(host).contains(marker) {
                return true
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("n62-external-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func aMixedRightToLeftFileIsShownOnTheFirstDisplay() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = PreviewHost()
        host.isolate(true, readingFrom: folder)
        host.show(text: Self.text, path: "README.md")

        #expect(await shows(Self.endMarker, in: host))
        let page = await pageText(host)
        #expect(page.contains("مرحبا بكم في القسم 1."))
        #expect(page.contains("Část 120"))
        // A line of Arabic text runs right to left on the page.
        let direction = try await host.controller.callJS(
            """
            const p = [...document.querySelectorAll('p')].find(e => e.textContent.startsWith('مرحبا'));
            return p ? getComputedStyle(p).direction : 'missing';
            """)
        #expect(direction as? String == "rtl")
    }

    @Test func aMixedRightToLeftFileIsShownAfterANoteOfTheVault() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = PreviewHost()
        host.show(text: "# Vault\n\nVaultNoteMarker\n", path: "Vault.md")
        #expect(await shows("VaultNoteMarker", in: host))

        host.isolate(true, readingFrom: folder)
        host.show(text: Self.text, path: "README.md")

        #expect(await shows(Self.endMarker, in: host))
        #expect(await !pageText(host).contains("VaultNoteMarker"))
    }
}
