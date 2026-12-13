import Foundation
import Testing

@testable import PreviewKit

/// Graphviz (DOT) and Markmap in the real page (macOS and iOS Simulator). The Graphviz engine is
/// WebAssembly, so these tests are also the check that WebAssembly runs under the page's CSP (ADR 0010).
@MainActor
@Suite struct GraphDiagramTests {
    static let dot = "```dot\ndigraph G {\n  Alice -> Bob [label=\"hello\"];\n  Bob -> Carol;\n}\n```\n"

    /// Counts every WebAssembly compile or instantiate call, so a pass cannot come from a JS fallback.
    static let countWasm = """
        window.__wasmCalls = 0;
        const count = (target, name) => {
          const original = target[name];
          target[name] = function (...args) { window.__wasmCalls++; return original.apply(this, args); };
        };
        count(WebAssembly, 'instantiate');
        count(WebAssembly, 'compile');
        const OriginalModule = WebAssembly.Module;
        WebAssembly.Module = function (...args) { window.__wasmCalls++; return new OriginalModule(...args); };
        return true
        """

    @Test func cspAllowsWebAssemblyButNotEval() async throws {
        let csp = PreviewSchemeHandler.contentSecurityPolicy(allowsRemoteImages: false)
        #expect(!csp.contains("'unsafe-eval'"))
        #expect(csp.contains("script-src 'self' 'wasm-unsafe-eval';"))
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        // eval and new Function stay blocked: only WebAssembly compilation is allowed
        let evalBlocked =
            await harness.js(
                "try { new Function('return 1')(); return false; } catch (e) { return e instanceof EvalError; }")
            as? Bool
        #expect(evalBlocked == true)
        // a minimal module (magic number and version) compiles
        let compiled =
            await harness.js(
                "const bytes = new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0]); "
                    + "return (await WebAssembly.compile(bytes)) instanceof WebAssembly.Module;"
            ) as? Bool
        #expect(compiled == true)
    }

    @Test func graphvizRunsWebAssemblyUnderThePageCSP() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        _ = await harness.js(Self.countWasm)
        let started = ContinuousClock.now
        try await harness.render(Self.dot, note: "G.md")
        await harness.diagramsIdle()
        let elapsed = started.duration(to: .now)
        #expect(
            harness.number(
                await harness.js("return document.querySelectorAll('.diagram[data-kind=graphviz] svg').length")) == 1)
        let labels =
            await harness.js(
                "return Array.from(document.querySelectorAll('.diagram[data-kind=graphviz] svg text')).map((t) => t.textContent).join(',')"
            ) as? String
        #expect(labels == "Alice,Bob,hello,Carol", "\(String(describing: labels))")
        let calls = harness.number(await harness.js("return window.__wasmCalls"))
        #expect(calls >= 1, "the Graphviz engine did not go through WebAssembly: \(calls)")
        #expect(harness.controller.consoleMessages.isEmpty, "\(harness.controller.consoleMessages)")
        print("graphviz first render incl. chunk load: \(elapsed), WebAssembly calls: \(calls)")
    }

    @Test func graphvizAliasAndInvalidSource() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        try await harness.render(
            "```graphviz\ngraph { a -- b }\n```\n\n```dot\ndigraph { a -> }\n```\n", note: "G.md")
        await harness.diagramsIdle()
        #expect(harness.number(await harness.js("return document.querySelectorAll('.diagram svg').length")) == 1)
        let error =
            await harness.js("return document.querySelector('.diagram-error pre')?.textContent ?? ''") as? String
        #expect(error?.isEmpty == false, "an invalid DOT source shows Graphviz' message in place of the diagram")
    }

    @Test func graphvizFollowsTheDarkTheme() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        harness.controller.setTheme(PreviewTheme(), colorScheme: .dark)
        try await harness.render(Self.dot, note: "G.md")
        await harness.diagramsIdle()
        let svg =
            await harness.js("return document.querySelector('.diagram[data-kind=graphviz] svg')?.outerHTML ?? ''")
            as? String
        #expect(svg?.contains("#f2f2f7") == true, "default strokes and text use the theme text colour")
        #expect(svg?.contains("fill=\"white\"") == false, "no white page background")
    }

    @Test func markmapRendersAStaticSVG() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        try await harness.render(
            "```markmap\n# Plan\n## Mac\n- editor\n- **preview**\n## iOS\n- capture\n```\n", note: "M.md")
        await harness.diagramsIdle()
        let result =
            await harness.js(
                """
                const svg = document.querySelector('.diagram[data-kind=markmap] svg.markmap');
                if (!svg) return null;
                return {
                  text: Array.from(svg.querySelectorAll('foreignObject')).map((f) => f.textContent.trim()).sort().join('|'),
                  viewBox: svg.getAttribute('viewBox'),
                  scripts: svg.querySelectorAll('script').length,
                  zoom: svg.querySelectorAll('.markmap-toolbar').length
                };
                """) as? [String: Any]
        let text = result?["text"] as? String
        #expect(text == "Mac|Plan|capture|editor|iOS|preview", "\(String(describing: text))")
        #expect((result?["viewBox"] as? String)?.isEmpty == false)
        #expect(result?["scripts"] as? Int == 0 && result?["zoom"] as? Int == 0)
        #expect(harness.controller.consoleMessages.isEmpty, "\(harness.controller.consoleMessages)")
    }

    @Test func markmapKeepsLabelWrappingAndLinksWork() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        try await harness.render(
            "```markmap\n# Map\n- [Web](https://example.com)\n- [Note](Vlozena.md)\n```\n", note: "M.md")
        await harness.diagramsIdle()
        let result =
            await harness.js(
                """
                const svg = document.querySelector('.diagram[data-kind=markmap] svg.markmap');
                if (!svg) return null;
                const web = svg.querySelector('a[data-external]');
                const note = svg.querySelector('a.md-link');
                return {
                  style: svg.getAttribute('style') || '',
                  web: web ? web.getAttribute('href') : null,
                  note: note ? note.dataset.path : null
                };
                """) as? [String: Any]
        #expect((result?["style"] as? String)?.contains("--markmap-max-width") == true, "\(String(describing: result))")
        #expect(result?["web"] as? String == "https://example.com")
        #expect(result?["note"] as? String == "Vlozena.md")
        // a click on the external link reaches the host
        _ = await harness.js("document.querySelector('.diagram svg a[data-external]').click(); return true")
        await harness.sleep(0.3)
        #expect(harness.urls.map(\.absoluteString) == ["https://example.com"])
    }
}
