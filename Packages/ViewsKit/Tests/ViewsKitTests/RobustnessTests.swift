import Foundation
import MarkdownKit
import Testing

@testable import ViewsKit

@Suite struct RobustnessTests {
    private var sampleVault: URL {
        TestVault.fixture.deletingLastPathComponent().appendingPathComponent("SampleVault", isDirectory: true)
    }

    private func markdownFiles(in root: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return [] }
        return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "md" }.sorted { $0.path < $1.path }
    }

    /// Setting a key in every note of the sample vault (BOM, CRLF, no newline at the end, invalid YAML, ...) either
    /// fails with a clear error or changes only the lines of that key.
    @Test func editingAnyNoteOfTheSampleVaultTouchesOnlyTheKey() throws {
        var edited = 0
        var refused = 0
        for url in markdownFiles(in: sampleVault) {
            let data = try Data(contentsOf: url)
            guard let text = String(data: data, encoding: .utf8) else { continue }
            let note = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
            do {
                let result = try FrontmatterEditor.set(.text("změněno"), forKey: "status", expected: .any, in: note)
                let before = TextLines.split(note).map(\.content)
                let after = TextLines.split(result).map(\.content)
                let hadFrontmatter = MarkdownDocument(note).frontmatter != nil
                let hadStatus = MarkdownDocument(note).frontmatter?["status"] != nil
                let added = after.count - before.count
                #expect(added == (hadStatus ? 0 : (hadFrontmatter ? 1 : 3)), "\(url.lastPathComponent)")
                // Lines that are neither the new nor the replaced key are the same, in the same order.
                let remaining = after.filter { !$0.hasPrefix("status:") && $0 != "---" }
                let original = before.filter { !$0.hasPrefix("status:") && $0 != "---" }
                #expect(remaining == original, "\(url.lastPathComponent)")
                let value = MarkdownDocument(result).frontmatter?["status"]
                #expect(value == .string("změněno"), "\(url.lastPathComponent)")
                edited += 1
            } catch is ViewEditError {
                #expect(MarkdownDocument(note).frontmatter?.error != nil, "\(url.lastPathComponent)")
                refused += 1
            }
        }
        #expect(edited > 20)
        #expect(refused >= 1)  // `format/Frontmatter neplatny.md`
    }

    @Test func noteWithBrokenFrontmatterStillShowsInATable() async throws {
        let env = try TestVault()
        try env.write("Projects/Rozbitá.md", "---\nstatus: [unclosed\n---\n\n# Rozbitá\n")
        let engine = try await env.engine()
        let definition = try parseDefinition(
            "type: table\nsource: folder:Projects\ncolumns: [title, status]\nfilter: title = Rozbitá")
        guard case .table(let result) = try await engine.evaluate(definition) else {
            Issue.record("not a table")
            return
        }
        #expect(result.rows.count == 1)
        #expect(result.rows[0].cells == [.text("Rozbitá"), .empty])
    }

    @Test func unicodeNamesAndDecomposedValuesWorkEndToEnd() async throws {
        let env = try TestVault()
        // `Ž` and `ů` decomposed, in the key, the value and the file name.
        try env.write("Projects/Zu\u{030A}rka.md", "---\nsta\u{0301}tus: Zlu\u{030C}ta\n---\n# Zu\u{030A}rka\n")
        let engine = try await env.engine()
        let definition = try parseDefinition(
            "type: table\nsource: folder:Projects\ncolumns: [title, stát]\nfilter: stát = žluta")
        guard case .table(let result) = try await engine.evaluate(definition) else {
            Issue.record("not a table")
            return
        }
        // The key is compared as written (docs/02: properties are keys as written), the value after NFC.
        #expect(result.rowCount == 0)
        let value = try parseDefinition(
            "type: table\nsource: folder:Projects\ncolumns: [title, status]\nfilter: title = zůrka")
        guard case .table(let found) = try await engine.evaluate(value) else {
            Issue.record("not a table")
            return
        }
        #expect(found.rowCount == 1)
    }

    @Test func aHugeValueAndManyNotesStayFast() async throws {
        let env = try TestVault(copyingFixture: false)
        for index in 0..<300 {
            try env.write("n/\(index).md", "---\nk: \(index % 7)\nprice: \(index)\n---\n# Note \(index)\n")
        }
        let engine = try await env.engine()
        let definition = try parseDefinition(
            "type: table\nsource: folder:n\ncolumns: [title, k, price]\nsort: k, price desc\ngroup: k\ntotals: price sum"
        )
        let started = Date()
        guard case .table(let result) = try await engine.evaluate(definition) else {
            Issue.record("not a table")
            return
        }
        #expect(result.rowCount == 300 && result.groups.count == 7)
        #expect(result.totals[0].value == .number(Double((0..<300).reduce(0, +))))
        #expect(Date().timeIntervalSince(started) < 10)
    }
}
