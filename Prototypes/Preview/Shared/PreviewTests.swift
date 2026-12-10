import Foundation
import WebKit

/// Self-test (`--selftest`) and benchmark (`--bench`) of the preview. Output is plain text, one
/// result per line (`PASS`/`FAIL`, `BENCH:{json}`), so it can be captured from stdout on both platforms.
@MainActor
final class PreviewTests: NSObject, PreviewControllerDelegate {
    let preview: PreviewController
    private var toggled: [Int] = []
    private var edited: [Int] = []
    private var opened: [(String?, String)] = []
    private var failures = 0

    init(preview: PreviewController) {
        self.preview = preview
        super.init()
        preview.delegate = self
    }

    // MARK: delegate (records what the page sent)

    func preview(_ preview: PreviewController, toggleTaskAtLine line: Int) { toggled.append(line) }
    func preview(_ preview: PreviewController, openNote path: String?, target: String, fragment: String) { opened.append((path, target)) }
    func preview(_ preview: PreviewController, openURL url: URL) {}
    func preview(_ preview: PreviewController, editLine line: Int) { edited.append(line) }

    // MARK: helpers

    private func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        if !ok { failures += 1 }
        out("\(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " – \(detail)")")
    }

    private func out(_ s: String) {
        print(s)
        fflush(stdout)
    }

    private func js(_ body: String, _ args: [String: Any] = [:]) async -> Any? {
        do {
            return try await preview.callAsync(body, arguments: args)
        } catch {
            out("JS error: \(error)")
            return nil
        }
    }

    private func num(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? .nan }

    private func sleep(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    private func longDocument(paragraphs: Int) -> String {
        (0..<paragraphs).map { "## Nadpis \($0)\n\nOdstavec číslo \($0) s textem, který je dost dlouhý na to, aby se zalamoval na víc řádků v úzkém okně a dělal výšku.\n" }.joined(separator: "\n")
    }

    private func bigNote(bytes: Int = 1_000_000) -> String {
        var parts: [String] = []
        var size = 0
        let bodies = preview.index.notes.compactMap { n -> String? in
            guard var t = preview.index.text(of: n) else { return nil }
            if t.hasPrefix("---\n"), let r = t.range(of: "\n---\n", range: t.index(t.startIndex, offsetBy: 3)..<t.endIndex) { t = String(t[r.upperBound...]) }
            // a "typical" long note: no diagrams and no embeds (those are measured separately)
            t = t.replacingOccurrences(of: #"(?s)```(?:mermaid|plantuml).*?```"#, with: "", options: .regularExpression)
            t = t.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.contains("![[") }.joined(separator: "\n")
            return t
        }
        while size < bytes {
            for b in bodies {
                parts.append(b)
                size += b.utf8.count + 2
                if size >= bytes { break }
            }
        }
        return parts.joined(separator: "\n\n")
    }

    // MARK: self-test

    func runSelfTest() async -> Int {
        await preview.waitUntilReady()
        check("module bundle loaded over note62://app (ES modules, CSP)", preview.isReady, String(format: "ready after %.0f ms", preview.readyAfter * 1000))

        // scheme handler: bundle, vault, traversal
        let status = await js("""
            const r = {};
            for (const u of ['note62://app/index.html', 'note62://vault/Uvod.md', 'note62://vault/attachments/Logo-2026-12-01-0900.svg',
                             'note62://vault/../../../../etc/hosts', 'note62://vault/%2e%2e/%2e%2e/%2e%2e/etc/hosts', 'note62://vault/..%2f..%2f..%2fetc/hosts',
                             'note62://app/../../../etc/hosts', 'note62://vault/Neexistuje.md', 'note62://other/x']) {
              try { const resp = await fetch(u); r[u] = resp.status + ' ' + (await resp.text()).length; } catch (e) { r[u] = 'error'; }
            }
            return r;
        """) as? [String: String] ?? [:]
        check("scheme handler serves the page and the vault", status["note62://app/index.html"]?.hasPrefix("200") == true && status["note62://vault/Uvod.md"]?.hasPrefix("200") == true && status["note62://vault/attachments/Logo-2026-12-01-0900.svg"]?.hasPrefix("200") == true, "\(status)")
        for u in ["note62://vault/../../../../etc/hosts", "note62://vault/%2e%2e/%2e%2e/%2e%2e/etc/hosts", "note62://vault/..%2f..%2f..%2fetc/hosts", "note62://app/../../../etc/hosts"] {
            let s = status[u] ?? "?"
            check("traversal refused: \(u)", s.hasPrefix("403") || s.hasPrefix("404") || s == "error", s)
        }
        check("missing file is 404, unknown host fails", status["note62://vault/Neexistuje.md"]?.hasPrefix("404") == true && (status["note62://other/x"]?.hasPrefix("404") == true || status["note62://other/x"] == "error"), "\(status["note62://vault/Neexistuje.md"] ?? "?") / \(status["note62://other/x"] ?? "?")")
        selfTestResolver()

        // CSP
        preview.clearConsole()
        let csp = await js("""
            const out = {};
            try { await fetch('https://example.com/'); out.fetch = 'allowed'; } catch (e) { out.fetch = 'blocked'; }
            try { (0, eval)('1'); out.eval = 'allowed'; } catch (e) { out.eval = 'blocked'; }
            const s = document.createElement('script'); s.textContent = 'window.__inline = 1'; document.head.appendChild(s);
            out.inline = window.__inline ? 'allowed' : 'blocked';
            out.img = await new Promise((res) => { const i = new Image(); i.onload = () => res('allowed'); i.onerror = () => res('blocked'); i.src = 'https://example.com/x.png'; });
            return out;
        """) as? [String: String] ?? [:]
        check("CSP blocks remote fetch, eval, inline script and remote images", csp["fetch"] == "blocked" && csp["eval"] == "blocked" && csp["inline"] == "blocked" && csp["img"] == "blocked", "\(csp)")

        // basic render, no errors
        preview.clearConsole()
        let uvod = preview.index.text(of: "Uvod.md") ?? ""
        let t = (try? await preview.update(text: uvod, notePath: "Uvod.md")) ?? [:]
        let lines = num(await js("return document.querySelectorAll('[data-line]').length"))
        check("renders Uvod.md with data-line elements", lines > 3, "\(Int(lines)) elements, \(t["total"] ?? "?") ms")
        check("no console errors during render", preview.consoleErrors.isEmpty, preview.consoleErrors.joined(separator: " | "))

        // task click -> Swift -> text edit
        toggled = []
        _ = try? await preview.update(text: "- [ ] a @2026-12-11\n- [x] b done:2026-12-10 ^id\n- [@] c\n", notePath: "T.md")
        _ = await js("document.querySelectorAll('button.task-circle')[1].click(); return 1")
        await sleep(0.1)
        check("click on task circle posts line to Swift", toggled == [1], "\(toggled)")
        let lines3 = ["- [ ] a @2026-12-11", "- [x] b done:2026-12-10 ^id", "- [@] c", "- [ ] d ^blk", "> - [ ] quoted"]
        let results = lines3.map { TaskEditing.toggled(line: $0, today: "2026-12-10") ?? "nil" }
        check("Swift edit: open -> done adds done:", results[0] == "- [x] a @2026-12-11 done:2026-12-10", results[0])
        check("Swift edit: done -> open removes done:", results[1] == "- [ ] b ^id", results[1])
        check("Swift edit: in progress -> done; block id stays last; quote prefix works", results[2] == "- [x] c done:2026-12-10" && results[3] == "- [x] d done:2026-12-10 ^blk" && results[4] == "> - [x] quoted done:2026-12-10", "\(results[2]) | \(results[3]) | \(results[4])")

        // CRLF: "\r\n" is one Character in Swift and must not leak into the edited line
        let crlf = "- [ ] first\r\n- [ ] second\r\n"
        let crlfEdit = TaskEditing.toggle(in: crlf, line: 0, today: "2026-12-10")
        check("CRLF: toggling keeps the line ending and the next line intact", crlfEdit?.text == "- [x] first done:2026-12-10\r\n- [ ] second\r\n", "\(String(describing: crlfEdit?.text.debugDescription))")
        let crlfBack = TaskEditing.toggle(in: "- [x] a done:2026-12-10\r\n- [ ] b", line: 0, today: "2026-12-10")
        check("CRLF: reopening a task", crlfBack?.text == "- [ ] a\r\n- [ ] b", "\(String(describing: crlfBack?.text.debugDescription))")

        // anchors inside a transcluded note: unique ids, links stay inside the embed
        let filler = (0..<40).map { "Odstavec \($0)\n" }.joined(separator: "\n")
        let embedded = "## Sekce\n\nobsah vložené\n\n" + filler + "\n[skok](#sekce)\n"
        let parentText = "# Sekce\n\n" + filler + "\n![[Vlozena]]\n"
        _ = try? await preview.callAsync("return await window.note62.update({text: parent, notePath: 'P.md', links: {Vlozena: 'Vlozena.md'}, noteLinks: {}, notes: {'Vlozena.md': embedded}, labels: {}})", arguments: ["parent": parentText, "embedded": embedded])
        let ids = await js("const ids = Array.from(document.querySelectorAll('[id]')).map(e => e.id); return JSON.stringify({unique: new Set(ids).size === ids.length, embed: !!document.getElementById('embed-1-sekce'), parent: !!document.getElementById('sekce')})") as? String ?? "?"
        check("transcluded headings get unique prefixed ids next to the parent's", ids == "{\"unique\":true,\"embed\":true,\"parent\":true}", ids)
        _ = await js("window.scrollTo(0, 0); document.querySelector('.transclusion a[href^=\"#embed-\"]').click(); return 1")
        await sleep(0.4)
        let top = num(await js("return document.getElementById('embed-1-sekce').getBoundingClientRect().top"))
        check("a link inside the embed scrolls to the embedded heading, not to the parent's", abs(top) < 5, "top \(top)")

        // clicks from a stale preview (text edited since, or another note open) are dropped
        toggled = []
        edited = []
        _ = try? await preview.update(text: "- [ ] a\n- [ ] b\n", notePath: "S.md")
        preview.scheduleUpdate(text: "- [ ] x\n- [ ] a\n- [ ] b\n", notePath: "S.md") // the editor changed, the preview still shows the old text
        _ = await js("document.querySelectorAll('button.task-circle')[1].click(); document.querySelector('li.task').dispatchEvent(new MouseEvent('dblclick', {bubbles: true})); return 1")
        await sleep(0.1)
        check("stale preview: task click and editLine are dropped after the text changed", toggled.isEmpty && edited.isEmpty, "\(toggled) \(edited)")
        await sleep(0.6) // the debounced update arrives, the preview is current again
        _ = await js("document.querySelectorAll('button.task-circle')[1].click(); return 1")
        await sleep(0.1)
        check("after the preview caught up, the same click is delivered", toggled == [1], "\(toggled)")
        toggled = []
        preview.scheduleUpdate(text: "- [ ] a\n", notePath: "Other.md") // another note was opened in the editor
        _ = await js("document.querySelectorAll('button.task-circle')[0].click(); return 1")
        await sleep(0.1)
        check("stale preview: clicks for another note are dropped", toggled.isEmpty, "\(toggled)")
        await sleep(0.6)

        // forged data-line values never reach the delegates
        edited = []
        toggled = []
        _ = try? await preview.update(text: "<p data-line=\"-1\" id=\"f1\">x</p>\n\n<p data-line=\"abc\" id=\"f2\">y</p>\n\n<p data-line=\"3\" id=\"f3\">z</p>\n", notePath: "F.md")
        _ = await js("for (const id of ['f1', 'f2', 'f3']) document.getElementById(id).dispatchEvent(new MouseEvent('dblclick', {bubbles: true})); return 1")
        await sleep(0.2)
        check("bridge: only a valid non-negative data-line is forwarded (editLine)", edited == [3], "\(edited)")

        // keys that look like Object.prototype members arrive as own keys and must not crash the renderer
        let pollution = try? await preview.callAsync("return await window.note62.update({text: '[[__proto__]] [[constructor]] [[toString]]', notePath: 'X.md', links, noteLinks: {}, notes: {}, labels: {}})", arguments: ["links": ["__proto__": "p.md"]])
        let hrefs = await js("return Array.from(document.querySelectorAll('a.wikilink')).map(a => a.getAttribute('href') || 'unresolved').join(',')") as? String ?? "?"
        check("wikilinks named __proto__ / constructor / toString: own key resolves, others stay unresolved", pollution != nil && hrefs == "note62://vault/p.md,unresolved,unresolved", hrefs)

        // the shared grammar: the very cases the JS test suite runs
        var grammarFailures: [String] = []
        for c in TaskGrammar.shared.cases {
            let re = TaskGrammar.shared.regex(c.token)
            let ns = c.text as NSString
            let found = re.matches(in: c.text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
            if found != c.expected { grammarFailures.append("\(c.token) \(c.text.debugDescription): \(found) != \(c.expected)") }
        }
        check("task grammar: all \(TaskGrammar.shared.cases.count) shared cases give the same matches as in JS", grammarFailures.isEmpty && TaskGrammar.shared.cases.count > 20, grammarFailures.joined(separator: " | "))
        let punct = TaskEditing.toggled(line: "- [x] a done:2026-12-10.", today: "2026-12-11")
        check("done: followed by punctuation is removed like the renderer shows it", punct == "- [ ] a.", punct ?? "nil")
        check("a task checkbox needs a space after ] (same as the renderer)", TaskEditing.toggled(line: "- [x]a", today: "2026-12-11") == nil)

        // inline code with a `done:` date is not metadata
        let codeLine = "- [x] Run `select done:2026-12-10 from tasks` done:2026-12-10"
        let reopened = TaskEditing.toggled(line: codeLine, today: "2026-12-11")
        check("reopening keeps `done:` inside inline code, removes the real token", reopened == "- [ ] Run `select done:2026-12-10 from tasks`", reopened ?? "nil")
        let completed = TaskEditing.toggled(line: "- [ ] Run `x done:2026-12-10 y`", today: "2026-12-11")
        check("completing adds a done: token although inline code contains one", completed == "- [x] Run `x done:2026-12-10 y` done:2026-12-11", completed ?? "nil")
        check("forged line numbers are rejected", TaskEditing.toggle(in: "- [ ] a\n", line: -1, today: "2026-12-10") == nil && TaskEditing.toggle(in: "- [ ] a\n", line: 99, today: "2026-12-10") == nil)

        // navigation policy and in-page fragment links
        let app = URL(string: "note62://app/index.html")
        check("navigation policy: app page and its fragments only", PreviewController.allowsNavigation(to: app, current: nil, isMainFrame: true) && PreviewController.allowsNavigation(to: URL(string: "note62://app/index.html#kapitola"), current: app, isMainFrame: true) && !PreviewController.allowsNavigation(to: URL(string: "note62://vault/evil.html"), current: app, isMainFrame: true) && !PreviewController.allowsNavigation(to: URL(string: "https://example.com/"), current: app, isMainFrame: true) && PreviewController.allowsNavigation(to: URL(string: "note62://vault/a.pdf"), current: app, isMainFrame: false))
        let embedFiller = (0..<80).map { "Odstavec \($0)\n" }.joined(separator: "\n")
        _ = try? await preview.update(text: "[dolů](#cíl) [[#Cíl]] [^1]\n\n" + embedFiller + "\n# Cíl\n\nkonec\n\n[^1]: pozn.\n", notePath: "F.md")
        _ = await js("window.scrollTo(0, 0); document.querySelector('a[href=\"#cíl\"]').click(); return 1")
        await sleep(0.3)
        let hash = await js("return location.hash + ' ' + Math.round(window.scrollY) + ' ' + (typeof window.note62)") as? String ?? "?"
        check("click on an in-page fragment link scrolls the preview (handled in JS, hash stays empty)", hash.hasPrefix(" ") && !hash.hasPrefix(" 0 ") && hash.hasSuffix("object"), hash)
        _ = await js("window.scrollTo(0, 0); document.querySelector('a.wikilink.self').click(); return 1")
        await sleep(0.3)
        let selfHash = await js("return location.hash + ' ' + Math.round(window.scrollY)") as? String ?? "?"
        check("click on a self wikilink ([[#Heading]]) scrolls the preview", selfHash.hasPrefix(" ") && !selfHash.hasPrefix(" 0"), selfHash)

        // forged PDF placeholder in raw HTML must not become a frame
        _ = try? await preview.update(text: "<div class=\"embed-pdf\" data-src=\"note62://vault/Uvod.md\"></div>\n\n<div class=\"embed-pdf\" data-src=\"note62://vault/../x.pdf\"></div>\n", notePath: "F.md")
        let frames = num(await js("return document.querySelectorAll('iframe').length"))
        check("forged embed-pdf placeholders (non-PDF, traversal) create no iframe", frames == 0, "\(frames) frames")

        // morphdom: node identity and scroll position
        let long = longDocument(paragraphs: 300)
        _ = try? await preview.update(text: long, notePath: "L.md")
        _ = await js("const h = document.getElementById('nadpis-150'); window.scrollTo(0, h.offsetTop - 120); h.__kept = true; window.__y0 = h.getBoundingClientRect().top; return 1")
        await sleep(0.3)
        _ = try? await preview.update(text: "Nový první odstavec.\n\n" + long + "\n\nNa konci.", notePath: "L.md")
        let kept = await js("const h = document.getElementById('nadpis-150'); return h.__kept === true")
        let dy = num(await js("return document.getElementById('nadpis-150').getBoundingClientRect().top - window.__y0"))
        out("anchor: \(String(describing: await js("return JSON.stringify(window.__anchorInfo)")))")
        check("morphdom keeps nodes with ids (identity)", (kept as? Bool) == true)
        check("content stays visually in place when a paragraph is inserted above (scroll anchor)", abs(dy) < 1.5, "delta \(dy) px")

        // scroll sync by data-line
        _ = try? await preview.update(text: long, notePath: "L.md")
        var worst = 0.0
        for target in [10.0, 123.0, 400.0, 777.0] {
            _ = await js("window.note62.scrollToLine(line); return 1", ["line": target])
            await sleep(0.3) // iOS applies window.scrollTo asynchronously
            let back = num(await js("return window.note62.firstVisibleLine()"))
            worst = max(worst, abs(back - target))
        }
        check("scrollToLine/firstVisibleLine round trip", worst <= 2, "max deviation \(worst) lines")

        // diagrams: cache by hash, errors in place
        let diag = "# D\n\n```mermaid\nflowchart LR\n  A --> B\n```\n\n```mermaid\nflowchart LR\n  A --> \n```\n\ntext\n"
        _ = try? await preview.update(text: diag, notePath: "D.md")
        let tD0 = Date()
        await preview.whenDiagramsIdle()
        let firstMermaid = Date().timeIntervalSince(tD0) * 1000
        let svgCount = num(await js("return document.querySelectorAll('.diagram svg').length"))
        let errCount = num(await js("return document.querySelectorAll('.diagram-error').length"))
        check("mermaid renders a diagram and shows an error block for a broken one", svgCount == 1 && errCount == 1, "svg \(svgCount), errors \(errCount), \(Int(firstMermaid)) ms after first update")
        _ = await js("document.querySelector('.diagram svg').__kept = true; return 1")
        let before = num(await js("return window.note62.stats().rendered"))
        _ = try? await preview.update(text: diag.replacingOccurrences(of: "text\n", with: "text changed\n"), notePath: "D.md")
        await preview.whenDiagramsIdle()
        let after = num(await js("return window.note62.stats().rendered"))
        let same = await js("return document.querySelector('.diagram svg').__kept === true")
        check("typing outside a diagram does not re-render it (cache by hash, same DOM node)", before == after && (same as? Bool) == true, "renders \(before) -> \(after)")
        _ = try? await preview.update(text: diag.replacingOccurrences(of: "A --> B", with: "A --> C"), notePath: "D.md")
        await preview.whenDiagramsIdle()
        let after2 = num(await js("return window.note62.stats().rendered"))
        check("editing the diagram re-renders it", after2 == after + 1, "renders \(after) -> \(after2)")

        // PlantUML in WebKit
        let uml = "```plantuml\n@startuml\nAlice -> Bob : ahoj\nBob --> Alice : zpět\n@enduml\n```\n"
        _ = try? await preview.update(text: uml, notePath: "U.md")
        let tU0 = Date()
        await preview.whenDiagramsIdle()
        let umlMs = Date().timeIntervalSince(tU0) * 1000
        let umlOK = num(await js("return document.querySelectorAll('.diagram[data-kind=plantuml] svg').length"))
        let umlErr = await js("return document.querySelector('.diagram[data-kind=plantuml] .diagram-error')?.textContent || ''") as? String ?? ""
        check("PlantUML (@plantuml/core) renders an SVG in WKWebView", umlOK == 1, "first render \(Int(umlMs)) ms \(umlErr)")

        // wikilink click -> openNote message
        opened = []
        _ = try? await preview.update(text: "[[Servis kola]] a [[Neexistuje]]", notePath: "Uvod.md")
        _ = await js("document.querySelector('a.wikilink').click(); return 1")
        await sleep(0.1)
        check("click on wikilink posts the resolved path", opened.first?.0 == "Projects/Kolo/Servis kola.md", "\(opened)")

        // images from the vault load through the handler
        _ = try? await preview.update(text: "![[Logo-2026-12-01-0900.svg]] ![[Kolo schema-2026-12-10-1530.png|200]]", notePath: "Uvod.md")
        await sleep(0.4)
        let imgs = await js("return Array.from(document.images).map(i => i.complete && i.naturalWidth > 0)") as? [Bool] ?? []
        check("vault images (svg, png) load via note62://vault", imgs.count == 2 && !imgs.contains(false), "\(imgs)")

        out(failures == 0 ? "SELFTEST OK" : "SELFTEST FAILED (\(failures))")
        return failures
    }

    private func selfTestResolver() {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("note62-resolve-\(UUID().uuidString)")
        let vault = tmp.appendingPathComponent("vault")
        try? fm.createDirectory(at: vault, withIntermediateDirectories: true)
        try? "secret".write(to: tmp.appendingPathComponent("secret.txt"), atomically: true, encoding: .utf8)
        try? "ok".write(to: vault.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try? fm.createSymbolicLink(at: vault.appendingPathComponent("link.txt"), withDestinationURL: tmp.appendingPathComponent("secret.txt"))
        func kind(_ s: String) -> String {
            switch NoteSchemeHandler.resolve(url: URL(string: s)!, appRoot: vault, vaultRoot: vault) {
            case .file: return "file"
            case .forbidden: return "forbidden"
            case .notFound: return "notFound"
            }
        }
        check("resolver: normal file", kind("note62://vault/a.txt") == "file")
        check("resolver: .. is forbidden", kind("note62://vault/../secret.txt") == "forbidden" && kind("note62://vault/x/../../secret.txt") == "forbidden")
        check("resolver: encoded .. and slashes are forbidden", kind("note62://vault/%2e%2e/secret.txt") == "forbidden" && kind("note62://vault/..%2fsecret.txt") == "forbidden")
        check("resolver: symlink leaving the vault is forbidden", kind("note62://vault/link.txt") == "forbidden")
        check("resolver: backslash and NUL are forbidden", kind("note62://vault/a%5Cb") == "forbidden" && kind("note62://vault/a%00.txt") == "forbidden")
        // vault files never run as a page
        let html = NoteSchemeHandler.vaultResponse(for: URL(fileURLWithPath: "/v/evil.html"))
        let svg = NoteSchemeHandler.vaultResponse(for: URL(fileURLWithPath: "/v/logo.svg"))
        check("vault HTML is served as text/plain and every vault response is sandboxed", html.mime.hasPrefix("text/plain") && html.headers["Content-Security-Policy"]?.contains("sandbox") == true && svg.mime == "image/svg+xml" && svg.headers["Content-Security-Policy"]?.contains("sandbox") == true, "\(html.mime) / \(svg.mime)")

        // links of a transcluded note resolve relative to that note
        for d in ["A", "B"] { try? fm.createDirectory(at: vault.appendingPathComponent(d), withIntermediateDirectories: true) }
        try? "[[Local]] ![[B/Embed]]".write(to: vault.appendingPathComponent("A/Main.md"), atomically: true, encoding: .utf8)
        try? "x".write(to: vault.appendingPathComponent("A/Local.md"), atomically: true, encoding: .utf8)
        try? "[[Local]]".write(to: vault.appendingPathComponent("B/Embed.md"), atomically: true, encoding: .utf8)
        try? "y".write(to: vault.appendingPathComponent("B/Local.md"), atomically: true, encoding: .utf8)
        let idx = VaultIndex(root: vault)
        let env = idx.environment(for: "A/Main.md", text: "[[Local]] ![[B/Embed]]")
        check("environment: transcluded note gets its own link map", env.links["Local"] as? String == "A/Local.md" && env.noteLinks["B/Embed.md"]?["Local"] as? String == "B/Local.md", "\(env.links) \(env.noteLinks)")

        // duplicate names: the same folder beats a subfolder (folder distance, docs/02)
        try? fm.createDirectory(at: vault.appendingPathComponent("A/Deep"), withIntermediateDirectories: true)
        try? "z".write(to: vault.appendingPathComponent("A/Deep/Local.md"), atomically: true, encoding: .utf8)
        let idx2 = VaultIndex(root: vault)
        let near = idx2.resolve(from: "A/Main.md", target: "Local")
        check("resolver: same folder beats a deeper duplicate", near?.path == "A/Local.md" && near?.ambiguous == false, "\(String(describing: near))")

        // a note first reached beyond the depth limit is processed again via a shorter path
        for (name, body) in [("Root", "![[Ra]]\n\n![[Rd]]"), ("Ra", "![[Rb]]"), ("Rb", "![[Rc]]"), ("Rc", "![[Rd]]"), ("Rd", "[[Rlocal]] ![[Re]]"), ("Rlocal", "l"), ("Re", "e")] {
            try? body.write(to: vault.appendingPathComponent("\(name).md"), atomically: true, encoding: .utf8)
        }
        let idx3 = VaultIndex(root: vault)
        let deep = idx3.environment(for: "Root.md", text: "![[Ra]]\n\n![[Rd]]")
        check("environment: shallower path revisits a note first seen beyond the depth limit", deep.noteLinks["Rd.md"]?["Rlocal"] as? String == "Rlocal.md" && deep.notes["Re.md"] == "e", "\(String(describing: deep.noteLinks["Rd.md"]))")
        try? fm.removeItem(at: tmp)
    }

    // MARK: benchmark

    private func stats(_ xs: [Double]) -> [String: Double] {
        let s = xs.sorted()
        guard !s.isEmpty else { return [:] }
        func q(_ p: Double) -> Double { s[min(s.count - 1, Int(Double(s.count) * p))] }
        return ["n": Double(s.count), "median": q(0.5), "p95": q(0.95), "max": s.last!, "min": s.first!]
    }

    private func report(_ name: String, _ value: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: [name: value], options: [.sortedKeys]),
              let s = String(data: data, encoding: .utf8) else { return }
        out("BENCH:" + s)
    }

    private func typing(text: String, notePath: String, iterations: Int) async -> [String: Any] {
        var buf = Array(text.utf16)
        let mid = buf.count / 2
        var e2e: [Double] = [], render: [Double] = [], sanitize: [Double] = [], morph: [Double] = [], env: [Double] = [], trip: [Double] = []
        var elements = 0.0
        for i in 0..<iterations {
            // insert one character in the middle of a paragraph: the typical edit
            buf.insert(UInt16(("a" as Unicode.Scalar).value) + UInt16(i % 20), at: mid + i)
            let s = String(decoding: buf, as: UTF16.self)
            guard let t = try? await preview.update(text: s, notePath: notePath) else { continue }
            e2e.append(num(t["endToEndMs"])); env.append(num(t["swiftEnvMs"])); trip.append(num(t["swiftRoundTripMs"]))
            render.append(num(t["render"])); sanitize.append(num(t["sanitize"])); morph.append(num(t["morph"]))
            elements = num(t["elements"])
        }
        return ["endToEnd": stats(e2e), "swiftEnv": stats(env), "swiftRoundTrip": stats(trip), "jsRender": stats(render), "jsSanitize": stats(sanitize), "jsMorph": stats(morph), "elements": elements, "bytes": text.utf8.count, "samplesMs": e2e.map { ($0 * 10).rounded() / 10 }]
    }

    func runBenchmark() async {
        await preview.waitUntilReady()
        report("loadToReadyMs", ["value": preview.readyAfter * 1000])

        // first render of a small note, then a diagram-heavy note (engines load lazily)
        let small = preview.index.text(of: "Uvod.md") ?? ""
        let first = (try? await preview.update(text: small, notePath: "Uvod.md")) ?? [:]
        report("firstRenderSmall", first)

        let dalsi = preview.index.text(of: "format/Dalsi prvky.md") ?? ""
        let t0 = Date()
        let dFirst = (try? await preview.update(text: dalsi, notePath: "format/Dalsi prvky.md")) ?? [:]
        await preview.whenDiagramsIdle()
        let dAll = Date().timeIntervalSince(t0) * 1000
        let st = await js("return window.note62.stats()") as? [String: Any] ?? [:]
        report("diagramNote", ["firstUpdate": dFirst, "untilDiagramsIdleMs": dAll, "stats": st])

        // many distinct diagrams: throughput of the engines (all new, none cached). Opt-in: with a hidden
        // window (no display session) WebKit throttles timers and this step can take minutes.
        if ProcessInfo.processInfo.environment["PREVIEW_DIAGRAM_THROUGHPUT"] != nil {
        var many = ""
        for i in 0..<20 { many += "```mermaid\nflowchart LR\n  A\(i) --> B\(i) --> C\(i)\n```\n\n" }
        for i in 0..<10 { many += "```plantuml\n@startuml\nA\(i) -> B\(i) : x\nB\(i) -> C\(i) : y\n@enduml\n```\n\n" }
        let tm = Date()
        out("many: updating")
        let manyResult = try? await preview.update(text: many, notePath: "Many.md")
        out("many: updated \(String(describing: manyResult)) – waiting for diagrams")
        await preview.whenDiagramsIdle(timeout: 90)
        out("many: idle")
        report("thirtyDistinctDiagrams", ["totalMs": Date().timeIntervalSince(tm) * 1000, "stats": await js("return window.note62.stats()") as? [String: Any] ?? [:]])
        }

        // typing in a small note (with diagrams cached) and in a 1 MB note
        report("typingSmallNote", await typing(text: small, notePath: "Uvod.md", iterations: 40))
        report("typingDiagramNote", await typing(text: dalsi, notePath: "format/Dalsi prvky.md", iterations: 30))
        let big = bigNote()
        let bigFirst = (try? await preview.update(text: big, notePath: "Big.md")) ?? [:]
        report("firstRenderBig", bigFirst)
        await preview.whenDiagramsIdle()
        report("typingBigNote", await typing(text: big, notePath: "Big.md", iterations: 20))

        // 1 MB of ordinary prose (fewer elements per byte than the task-heavy vault notes)
        var prose = ""
        var n = 0
        while prose.utf8.count < 1_000_000 {
            if n % 25 == 0 { prose += "## Kapitola \(n / 25)\n\n" }
            prose += "Odstavec \(n) s **tučným** a *kurzívním* textem, odkazem [[Servis kola]], kódem `x = \(n)` a delší větou, aby měl odstavec rozumnou délku jako v běžné poznámce.\n\n"
            n += 1
        }
        let proseFirst = (try? await preview.update(text: prose, notePath: "Prose.md")) ?? [:]
        report("firstRenderProse1MB", proseFirst)
        report("typingProse1MB", await typing(text: prose, notePath: "Prose.md", iterations: 15))

        // scroll position kept while typing in the big note
        _ = await js("window.scrollTo(0, 200000); window.__y0 = window.scrollY; return 1")
        let y0 = num(await js("return window.__y0"))
        _ = try? await preview.update(text: "x " + big, notePath: "Big.md")
        let y1 = num(await js("return window.scrollY"))
        report("scrollKeptBig", ["before": y0, "after": y1])

        // every note of the sample vault
        var rows: [[String: Any]] = []
        var errorsTotal = 0
        var consoleTotal = 0
        for n in preview.index.notes {
            preview.clearConsole()
            let text = preview.index.text(of: n) ?? ""
            let r = (try? await preview.update(text: text, notePath: n)) ?? [:]
            await preview.whenDiagramsIdle()
            let errs = num(await js("return document.querySelectorAll('.diagram-error').length"))
            errorsTotal += Int(errs)
            consoleTotal += preview.consoleErrors.count
            rows.append(["note": n, "total": r["total"] ?? 0, "elements": r["elements"] ?? 0, "diagramErrors": errs, "console": preview.consoleErrors])
        }
        report("allNotes", ["count": rows.count, "diagramErrors": errorsTotal, "consoleErrors": consoleTotal, "rows": rows])
        out("BENCH DONE")
    }
}
