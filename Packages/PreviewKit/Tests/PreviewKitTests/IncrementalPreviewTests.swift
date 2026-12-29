import Foundation
import Testing
import WebKit

@testable import PreviewKit

/// Incremental rendering, theme and diagrams in a real `WKWebView` (macOS and iOS Simulator).
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct IncrementalPreviewTests {
    // MARK: incremental rendering

    private let prose: String = {
        var text = ""
        for chapter in 0..<30 {
            text += "## Kapitola \(chapter)\n\n"
            for paragraph in 0..<6 {
                text +=
                    "Odstavec \(chapter).\(paragraph) s **tučným** a *kurzívním* textem, `kódem` a odkazem [[Vlozena]].\n\n"
            }
            text += "- [ ] úkol \(chapter) @2026-12-1\(chapter % 10) !!\n- [x] hotovo\n\n"
        }
        return text
    }()

    @Test func typingIsIncrementalAndSendsOnlyTheChange() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        var text = prose
        let first = try await harness.render(text)
        #expect(first.mode == "full" && first.transport == .text)
        var incremental = 0
        var patches = 0
        for step in 0..<12 {
            let at = text.index(text.startIndex, offsetBy: 4000 + step * 7)
            text.insert(contentsOf: step % 4 == 3 ? "\n\nNový odstavec\n\n" : "x", at: at)
            let report = try await harness.render(text)
            if report.mode == "incremental" { incremental += 1 }
            if report.transport == .patch { patches += 1 }
            #expect(
                report.windowCharacters < 2500 || report.mode != "incremental",
                "a few blocks, not the note: \(report.windowCharacters)")
        }
        #expect(incremental >= 10, "typing in prose takes the incremental path (\(incremental) of 12)")
        #expect(patches == 12)
        #expect(await harness.pageMatchesFreshRender())
        #expect(harness.controller.consoleMessages.isEmpty, "\(harness.controller.consoleMessages)")
    }

    @Test func aPageThatLostItsTextIsResynchronised() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        try await harness.render(prose)
        // something else changed the page's text behind the controller's back
        _ = await harness.js("await window.note62.update({text: 'jiný text', notePath: 'N.md', rev: 4242}); return 1")
        let edited = prose + "\nKonec.\n"
        let report = try await harness.render(edited)
        #expect(report.transport == .text, "the patch was refused and the whole text sent")
        #expect(await harness.pageMatchesFreshRender())
        let last = await harness.js("return document.querySelector('#content > p:last-of-type').textContent") as? String
        #expect(last == "Konec.")
    }

    @Test func randomEditsGiveTheSameDOMAsAFullRender() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        harness.controller.environment = PreviewEnvironment(
            links: ["Vlozena": PreviewLinkTarget(path: "Vlozena.md")],
            embeddedNotes: ["Vlozena.md": "## Sekce\n\nvložený text ^b\n"])
        var text =
            """
            ---
            title: Test
            ---

            # Nadpis

            ${toc}

            Odstavec s [[Vlozena]], `kódem` a poznámkou[^1].

            > [!tip] Tip
            > Text callout [[Vlozena#Sekce]].

            | a | b |
            |---|---|
            | 1 | 2 |

            - [ ] úkol @2026-12-11 !!
              - [x] podúkol done:2026-12-10
            - [@] další ^id

            ```swift
            let x = 1
            ```

            ![[Vlozena]]

            [ref]: https://example.com/
            Text s [odkazem][ref] a ==zvýrazněním== a $x^2$.

            Text s <kbd>Cmd</kbd> a ==zvýrazněním==.

            [^1]: Poznámka pod čarou.
            """
        // (raw HTML that is not self-contained turns the note into one piece for good: that is covered in Web/test)
        let pieces = [
            "\n", "\n\n", "x", "č", "- ", "- [ ] ", "> ", "|", "[[", "]]", "![[Vlozena]]", "[^2]", "%%", "    ", "# ",
            "```", "$$",
        ]
        var rng = SeededGenerator(seed: 20_261_211)
        try await harness.render(text)
        var modes: [String: Int] = [:]
        for step in 0..<60 {
            let units = Array(text.utf16)
            let at = Int.random(in: 0...units.count, using: &rng)
            switch Int.random(in: 0..<3, using: &rng) {
            case 0:
                let insert = pieces.randomElement(using: &rng)!
                text = String(decoding: units[..<at] + Array(insert.utf16) + units[at...], as: UTF16.self)
            case 1:
                let end = min(units.count, at + Int.random(in: 1...12, using: &rng))
                text = String(decoding: units[..<at] + units[end...], as: UTF16.self)
            default:
                text = String(decoding: units[..<at] + Array("abc".utf16) + units[at...], as: UTF16.self)
            }
            let report = try await harness.render(text)
            modes[report.mode, default: 0] += 1
            let equal = await harness.pageMatchesFreshRender()
            #expect(equal, "step \(step) (\(report.mode))")
            if !equal { break }
        }
        #expect(modes["incremental", default: 0] >= 3, "\(modes)")
    }

    @Test func environmentChangesRenderTheNoteAgain() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        try await harness.render("[[Vlozena]]", note: "N.md")
        #expect(
            await harness.js("return document.querySelector('a.wikilink').classList.contains('unresolved')") as? Bool
                == true)
        harness.controller.environment.links["Vlozena"] = PreviewLinkTarget(path: "Vlozena.md")
        await harness.controller.waitUntilRendered()  // the controller re-renders on its own
        #expect(
            await harness.js("return document.querySelector('a.wikilink').getAttribute('href')") as? String
                == "note62://vault/Vlozena.md")
        #expect(await harness.pageMatchesFreshRender())
    }

    // MARK: theme

    @Test func themeVariablesAreAppliedAsPropertiesOnly() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        harness.controller.setTheme(
            PreviewTheme(css: "--n62-accent: #ff0000; --n62-bg: #101010; background: red; --n62-x: url(x)"),
            colorScheme: .dark)
        await harness.sleep(0.4)
        let state =
            await harness.js(
                """
                const s = getComputedStyle(document.documentElement); const root = document.documentElement;
                return [s.getPropertyValue('--n62-accent').trim(), s.getPropertyValue('--n62-bg').trim(), root.dataset.theme,
                  root.style.background || '', s.getPropertyValue('--n62-x').trim()].join('|')
                """
            ) as? String
        #expect(state == "#ff0000|#101010|dark||", "\(state ?? "?")")
        // the page checks again: a value that slips past Swift is refused there
        let result =
            await harness.js(
                "return window.note62.setThemeVariables({'--n62-a': 'red', '--n62-b': 'url(x)', 'color': 'red', '--n62-c': 'a; b: c'})"
            ) as? [String: Any]
        #expect(result?["applied"] as? Int == 1 && result?["rejected"] as? Int == 3, "\(String(describing: result))")
        harness.controller.setTheme(PreviewTheme(), colorScheme: .light)
        await harness.sleep(0.3)
        #expect(
            await harness.js("return getComputedStyle(document.documentElement).getPropertyValue('--n62-a').trim()")
                as? String == "")
        #expect(await harness.js("return document.documentElement.dataset.theme") as? String == "light")
    }

    // MARK: diagrams

    @Test func diagramsRenderOnceAndErrorsStayInPlace() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let diagram =
            "# D\n\n```mermaid\nflowchart LR\n  A --> B\n```\n\n```mermaid\nflowchart LR\n  A --> \n```\n\ntext\n"
        try await harness.render(diagram, note: "D.md")
        await harness.diagramsIdle()
        #expect(harness.number(await harness.js("return document.querySelectorAll('.diagram svg').length")) == 1)
        #expect(
            harness.number(await harness.js("return document.querySelectorAll('.diagram-error').length")) == 1,
            "a broken diagram is a red block, the rest works")
        _ = await harness.js("document.querySelector('.diagram svg').__kept = true; return 1")
        let before = harness.number(await harness.js("return window.note62.stats().rendered"))
        try await harness.render(diagram.replacingOccurrences(of: "text\n", with: "text changed\n"), note: "D.md")
        await harness.diagramsIdle()
        let after = harness.number(await harness.js("return window.note62.stats().rendered"))
        let kept = await harness.js("return document.querySelector('.diagram svg').__kept === true") as? Bool
        #expect(
            before == after && kept == true, "typing outside a diagram does not render it again: \(before) -> \(after)")
        try await harness.render(diagram.replacingOccurrences(of: "A --> B", with: "A --> C"), note: "D.md")
        await harness.diagramsIdle()
        #expect(
            harness.number(await harness.js("return window.note62.stats().rendered")) == after + 1,
            "editing the diagram renders it again")
        #expect(await harness.pageMatchesFreshRender())
    }

    @Test func plantUMLRendersInTheWebView() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        try await harness.render(
            "```plantuml\n@startuml\nAlice -> Bob : ahoj\nBob --> Alice : zpět\n@enduml\n```\n", note: "U.md")
        await harness.diagramsIdle()
        #expect(
            harness.number(
                await harness.js("return document.querySelectorAll('.diagram[data-kind=plantuml] svg').length")) == 1)
        #expect(harness.controller.consoleMessages.isEmpty, "\(harness.controller.consoleMessages)")
    }

    /// A diagram file that a note embeds: the host gives the page the code block of the diagram as the text of an
    /// embedded note (the path of the page ends with `.md`), so the page draws it like a block of the note.
    @Test func anEmbeddedDiagramFileIsDrawnLikeABlock() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let path = "Docs/tok.puml.n62diagram.md"
        harness.controller.environment = PreviewEnvironment(
            links: [
                "tok.puml": PreviewLinkTarget(path: path),
                "flow.mermaid": PreviewLinkTarget(path: "flow.mermaid.n62diagram.md"),
            ],
            embeddedNotes: [
                path: "```plantuml\n@startuml\nAlice -> Bob : ahoj\n@enduml\n```\n",
                "flow.mermaid.n62diagram.md": "```mermaid\nflowchart LR\n  A --> B\n```\n",
            ])
        try await harness.render("Před\n\n![[tok.puml]]\n\n![[flow.mermaid]]\n\n![[chybi.puml]]\n", note: "N.md")
        await harness.diagramsIdle()
        let drawn =
            await harness.js(
                """
                return JSON.stringify({
                  plantuml: document.querySelectorAll('.transclusion .diagram[data-kind=plantuml] svg').length,
                  mermaid: document.querySelectorAll('.transclusion .diagram[data-kind=mermaid] svg').length,
                  missing: document.querySelectorAll('.wikilink.unresolved.embed').length,
                  files: document.querySelectorAll('a.embed-file').length
                })
                """
            ) as? String
        #expect(drawn == "{\"plantuml\":1,\"mermaid\":1,\"missing\":1,\"files\":0}", "\(drawn ?? "?")")
        #expect(harness.controller.consoleMessages.isEmpty, "\(harness.controller.consoleMessages)")
    }
}
