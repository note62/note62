import Foundation
import Testing

@testable import PreviewKit

/// A single line break in the preview: `<br>` by default, a space with `strictLineBreaks` (docs/02).
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct LineBreakTests {
    // MARK: Line breaks (docs/02)

    @Test func environmentCarriesTheStrictLineBreaksOption() {
        #expect(PreviewEnvironment().json["strictLineBreaks"] as? Bool == false)
        #expect(PreviewEnvironment(strictLineBreaks: true).json["strictLineBreaks"] as? Bool == true)
        #expect(PreviewEnvironment() != PreviewEnvironment(strictLineBreaks: true))
    }

    @Test func singleLineBreakIsABreakUnlessStrict() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        // the empty marks of the lines (`plugins/linemarks.js`) and the spans of the positions (`plugins/srcpos.js`) are not what is asked about
        let query =
            "return document.querySelector('p').innerHTML.replace(/<span class=\"nl\"[^>]*><\\/span>/g, '')"
            + ".replace(/<span data-sp=\"[^\"]*\">([^<]*)<\\/span>/g, '$1')"
        harness.controller.environment = PreviewEnvironment(
            links: ["Vlozena": PreviewLinkTarget(path: "Vlozena.md")], embeddedNotes: ["Vlozena.md": "x\ny\n"])
        try await harness.render("a\nb\n", note: "L.md")
        #expect((await harness.js(query) as? String)?.contains("a<br>") == true)
        // the option re-renders the shown note
        harness.controller.environment.strictLineBreaks = true
        await harness.sleep(0.4)
        let strict = await harness.js(query) as? String
        #expect(strict?.contains("<br") == false, "\(strict ?? "?")")
        #expect(strict?.contains("a\nb") == true)
        // an embedded note follows the same option
        try await harness.render("![[Vlozena]]\n", note: "L.md")
        let embedded = await harness.js("return document.querySelector('.transclusion').innerHTML") as? String
        #expect(embedded?.contains("<br") == false, "\(embedded ?? "?")")
        harness.controller.environment.strictLineBreaks = false
        await harness.sleep(0.4)
        let loose = await harness.js("return document.querySelector('.transclusion').innerHTML") as? String
        #expect(loose?.contains("x<br>") == true, "\(loose ?? "?")")
    }
}
