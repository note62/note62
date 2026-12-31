import Foundation
import Testing

@testable import PreviewKit

/// Links of the page to files whose names have an accent (docs/02: names are compared in NFC).
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct PreviewUnicodeLinksTests {
    /// A file name is one name composed or decomposed (`\u{ed}`, `i\u{301}`): the page finds the target whichever form
    /// the disk and the text have, and keeps the path as the disk has it.
    @Test(arguments: [("Jard\u{ed}n", "Jardi\u{301}n"), ("Jardi\u{301}n", "Jard\u{ed}n")])
    func linksAreFoundInBothUnicodeForms(disk: String, typed: String) async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        harness.controller.environment = PreviewEnvironment(
            links: [
                disk: PreviewLinkTarget(path: "\(disk).md"),
                "Fotos/\(disk).png": PreviewLinkTarget(path: "Fotos/\(disk).png"),
            ], embeddedNotes: ["\(disk).md": "Texto del jard\u{ed}n"])
        try await harness.render(
            "[[\(typed)]] [[\(typed)#Riego|otro]] ![[Fotos/\(typed).png]]\n\n![[\(typed)]]\n", note: "Inicio.md")
        let found =
            await harness.js(
                """
                return JSON.stringify([document.querySelectorAll('.unresolved').length,
                  document.querySelectorAll('.transclusion').length,
                  ...Array.from(document.querySelectorAll('a.wikilink, img.embed')).map(e => e.dataset.path)])
                """) as? String
        let paths = try JSONSerialization.jsonObject(with: Data((found ?? "[]").utf8)) as? [Any] ?? []
        #expect(paths.first as? Int == 0, "no link is shown as not found: \(found ?? "?")")
        #expect(paths.dropFirst().first as? Int == 1, "the note is embedded")
        let scalars = paths.dropFirst(2).compactMap { ($0 as? String).map { Array($0.unicodeScalars) } }
        let expected = ["\(disk).md", "\(disk).md", "Fotos/\(disk).png"].map { Array($0.unicodeScalars) }
        #expect(scalars == expected, "the paths are spelled as on the disk")
    }
}
