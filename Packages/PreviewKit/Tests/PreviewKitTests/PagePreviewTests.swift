import Foundation
import Testing
import WebKit

@testable import PreviewKit

/// Self-test of the preview in a real `WKWebView` (runs on macOS and in the iOS Simulator): the scheme and its
/// limits, the CSP, the bridge, rendering, scrolling and diagrams. The page is the bundled one.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct PagePreviewTests {
    /// JavaScript that ⌥-clicks the element an expression yields (into the editor, docs/04).
    static func optionClick(_ element: String) -> String {
        "\(element).dispatchEvent(new MouseEvent('click', {bubbles: true, cancelable: true, altKey: true}));"
    }

    /// A heading and a paragraph long enough to wrap, for notes that need some height.
    static func chapter(_ number: Int) -> String {
        let text = "s textem, který je dost dlouhý na to, aby se zalamoval na víc řádků v úzkém okně a dělal výšku."
        return "## Nadpis \(number)\n\nOdstavec číslo \(number) \(text)\n"
    }

    @Test func pageLoadsThroughTheSchemeUnderTheCSP() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        #expect(harness.controller.isReady)
        #expect(harness.controller.consoleMessages.isEmpty, "\(harness.controller.consoleMessages)")

        let status =
            await harness.js(
                """
                const r = {};
                for (const u of ['note62://app/index.html', 'note62://vault/Vlozena.md', 'note62://vault/attachments/logo.svg',
                                 'note62://vault/../secret.txt', 'note62://vault/%2e%2e/secret.txt', 'note62://vault/..%2fsecret.txt',
                                 'note62://app/../../../etc/hosts', 'note62://vault/Neexistuje.md', 'note62://other/x']) {
                  try {
                    const resp = await fetch(u); r[u] = resp.status + ' ' + (await resp.text()).length;
                  } catch (e) { r[u] = 'error'; }
                }
                return r;
                """) as? [String: String] ?? [:]
        #expect(status["note62://app/index.html"]?.hasPrefix("200") == true)
        #expect(status["note62://vault/Vlozena.md"]?.hasPrefix("200") == true)
        #expect(status["note62://vault/attachments/logo.svg"]?.hasPrefix("200") == true)
        for url in [
            "note62://vault/../secret.txt", "note62://vault/%2e%2e/secret.txt", "note62://vault/..%2fsecret.txt",
            "note62://app/../../../etc/hosts",
        ] {
            let s = status[url] ?? "?"
            #expect(s.hasPrefix("403") || s.hasPrefix("404") || s == "error", "\(url): \(s)")
            #expect(!s.hasSuffix(" 6"), "the secret file must not be served: \(url)")  // "secret" has 6 characters
        }
        #expect(status["note62://vault/Neexistuje.md"]?.hasPrefix("404") == true)
        #expect(status["note62://other/x"] == "error" || status["note62://other/x"]?.hasPrefix("404") == true)
    }

    @Test func cspBlocksRemoteCodeAndImages() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let csp =
            await harness.js(
                """
                const out = {};
                try { await fetch('https://example.com/'); out.fetch = 'allowed'; } catch (e) { out.fetch = 'blocked'; }
                try { (0, eval)('1'); out.eval = 'allowed'; } catch (e) { out.eval = 'blocked'; }
                const s = document.createElement('script'); s.textContent = 'window.__inline = 1'; document.head.appendChild(s);
                out.inline = window.__inline ? 'allowed' : 'blocked';
                out.img = await new Promise((res) => {
                  const i = new Image(); i.onload = () => res('allowed'); i.onerror = () => res('blocked');
                  i.src = 'https://example.com/x.png';
                });
                return out;
                """) as? [String: String] ?? [:]
        #expect(csp == ["fetch": "blocked", "eval": "blocked", "inline": "blocked", "img": "blocked"], "\(csp)")
    }

    @Test func rendersANote() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let report = try await harness.render(
            "---\ntitle: T\n---\n\n# Nadpis\n\nOdstavec s **tučným** a [[Vlozena]].\n\n- [ ] úkol @2026-12-11\n",
            note: "Uvod.md")
        #expect(report.mode == "full" && report.blocks == 3)
        let lines = harness.number(await harness.js("return document.querySelectorAll('[data-line]').length"))
        #expect(lines >= 3)
        #expect(harness.controller.consoleMessages.isEmpty, "\(harness.controller.consoleMessages)")
        // The properties are in the right panel, not in the preview.
        let details = harness.number(await harness.js("return document.querySelectorAll('details').length"))
        #expect(details == 0)
    }

    // MARK: bridge

    @Test func taskClickReachesTheHostWithItsLine() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        try await harness.render("- [ ] a @2026-12-11\n- [x] b done:2026-12-10 ^id\n- [@] c\n")
        _ = await harness.js("document.querySelectorAll('button.task-circle')[1].click(); return 1")
        await harness.sleep(0.15)
        #expect(harness.toggled == [1])
    }

    @Test func staleClicksAreDropped() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        try await harness.render("- [ ] a\n- [ ] b\n", note: "S.md")
        // the editor changed, the preview still shows the old text
        harness.controller.setDocument(text: "- [ ] x\n- [ ] a\n- [ ] b\n", notePath: "S.md")
        _ = await harness.js(
            "document.querySelectorAll('button.task-circle')[1].click(); "
                + Self.optionClick("document.querySelector('li.task')") + " return 1"
        )
        await harness.sleep(0.15)
        #expect(
            harness.toggled.isEmpty && harness.editedAt.isEmpty,
            "stale preview: \(harness.toggled) \(harness.editedAt)")
        await harness.sleep(0.7)  // the debounced update arrives, the preview is current again
        _ = await harness.js("document.querySelectorAll('button.task-circle')[1].click(); return 1")
        await harness.sleep(0.15)
        #expect(harness.toggled == [1], "after the preview caught up: \(harness.toggled)")
        harness.toggled = []
        // another note was opened in the editor
        harness.controller.setDocument(text: "- [ ] a\n", notePath: "Other.md")
        _ = await harness.js("document.querySelectorAll('button.task-circle')[0].click(); return 1")
        await harness.sleep(0.15)
        #expect(harness.toggled.isEmpty, "clicks for another note: \(harness.toggled)")
    }

    @Test func forgedLineNumbersAndMessagesNeverReachTheHost() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        try await harness.render(
            "<p data-line=\"-1\" id=\"f1\">x</p>\n\n<p data-line=\"abc\" id=\"f2\">y</p>\n\n<p data-line=\"3\" id=\"f3\">z</p>\n",
            note: "F.md")
        _ = await harness.js(
            "for (const id of ['f1', 'f2', 'f3']) " + Self.optionClick("document.getElementById(id)") + " return 1"
        )
        await harness.sleep(0.2)
        #expect(
            harness.editedAt.map(\.line) == [3],
            "only a valid non-negative data-line is forwarded: \(harness.editedAt)")

        // anything the page posts is validated in Swift, even a message a script would never send
        _ = await harness.js(
            """
            const post = (m) => window.webkit.messageHandlers.note62.postMessage(m);
            post({type: 'openURL', url: 'file:///etc/hosts'});
            post({type: 'openURL', url: 'javascript:alert(1)'});
            post({type: 'openURL', url: 'note62://vault/evil.html'});
            post({type: 'openURL', url: 'https://example.com/ok'});
            post({type: 'openNote', path: '../../etc/hosts', target: 'x', fragment: ''});
            post({type: 'openNote', path: 'ok/Note.md', target: 'Note', fragment: ''});
            post({type: 'toggleTask', line: -5, rev: 1, note: 'F.md'});
            post({type: 'toggleTask', line: 2});
            post({type: 'scrolled', line: 'NaN'});
            post({type: 'nonsense'});
            return 1
            """)
        await harness.sleep(0.2)
        #expect(harness.urls.map(\.absoluteString) == ["https://example.com/ok"])
        #expect(harness.opened.count == 1 && harness.opened[0].path == "ok/Note.md")
        #expect(harness.toggled.isEmpty && harness.scrolls.isEmpty)
    }

    @Test func linkClicksArriveAsEvents() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        harness.controller.environment = PreviewEnvironment(links: ["Vlozena": PreviewLinkTarget(path: "Vlozena.md")])
        try await harness.render(
            "[[Vlozena]] [[Nic]] [web](https://example.com/a) [rel](Vlozena.md#cil)", note: "Uvod.md")
        _ = await harness.js(
            "for (const s of ['a.wikilink', 'a.wikilink.unresolved', 'a.external', 'a.md-link']) document.querySelector(s).click();"
        )
        await harness.sleep(0.15)
        #expect(harness.opened.count == 3)
        #expect(harness.opened.first?.path == "Vlozena.md")
        #expect(harness.opened[1].path == nil && harness.opened[1].target == "Nic")
        #expect(harness.opened[2].path == "Vlozena.md")
        #expect(harness.urls.map(\.absoluteString) == ["https://example.com/a"])
    }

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

    @Test func keysThatLookLikeObjectMembersDoNotBreakTheRenderer() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        harness.controller.environment = PreviewEnvironment(links: ["__proto__": PreviewLinkTarget(path: "p.md")])
        try await harness.render("[[__proto__]] [[constructor]] [[toString]]", note: "X.md")
        let hrefs =
            await harness.js(
                "return Array.from(document.querySelectorAll('a.wikilink')).map(a => a.getAttribute('href') || 'unresolved').join(',')"
            ) as? String
        #expect(hrefs == "note62://vault/p.md,unresolved,unresolved", "\(hrefs ?? "?")")
    }

    // MARK: DOM

    @Test func transclusionAnchorsAreUniqueAndLinksStayInTheEmbed() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let filler = (0..<40).map { "Odstavec \($0)\n" }.joined(separator: "\n")
        let embedded = "## Sekce\n\nobsah vložené\n\n" + filler + "\n[skok](#sekce)\n"
        harness.controller.environment = PreviewEnvironment(
            links: ["Vlozena": PreviewLinkTarget(path: "Vlozena.md")], embeddedNotes: ["Vlozena.md": embedded])
        try await harness.render("# Sekce\n\n" + filler + "\n![[Vlozena]]\n", note: "P.md")
        let ids =
            await harness.js(
                """
                const ids = Array.from(document.querySelectorAll('[id]')).map(e => e.id);
                return JSON.stringify({unique: new Set(ids).size === ids.length,
                  embed: !!document.getElementById('embed-1-sekce'), parent: !!document.getElementById('sekce')})
                """
            ) as? String
        #expect(ids == "{\"unique\":true,\"embed\":true,\"parent\":true}", "\(ids ?? "?")")
        _ = await harness.js(
            "window.scrollTo(0, 0); document.querySelector('.transclusion a[href^=\"#embed-\"]').click(); return 1")
        await harness.sleep(0.4)
        let top = harness.number(
            await harness.js("return document.getElementById('embed-1-sekce').getBoundingClientRect().top"))
        #expect(abs(top) < 5, "a link inside the embed scrolls to the embedded heading: top \(top)")
    }

    @Test func fragmentLinksScrollInThePage() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let filler = (0..<80).map { "Odstavec \($0)\n" }.joined(separator: "\n")
        try await harness.render(
            "[dolů](#cíl) [[#Cíl]] [^1]\n\n" + filler + "\n# Cíl\n\nkonec\n\n[^1]: pozn.\n", note: "F.md")
        _ = await harness.js("window.scrollTo(0, 0); document.querySelector('a[href=\"#cíl\"]').click(); return 1")
        await harness.sleep(0.3)
        let hash =
            await harness.js("return location.hash + ' ' + Math.round(window.scrollY) + ' ' + (typeof window.note62)")
            as? String ?? "?"
        #expect(
            hash.hasPrefix(" ") && !hash.hasPrefix(" 0 ") && hash.hasSuffix("object"),
            "handled in the page, location.hash stays empty: \(hash)")
        _ = await harness.js("window.scrollTo(0, 0); document.querySelector('a.wikilink.self').click(); return 1")
        await harness.sleep(0.3)
        let selfHash = await harness.js("return location.hash + ' ' + Math.round(window.scrollY)") as? String ?? "?"
        #expect(selfHash.hasPrefix(" ") && !selfHash.hasPrefix(" 0"), "[[#Heading]] scrolls the preview: \(selfHash)")
    }

    @Test func pdfFramesOnlyForRealVaultPDFs() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        try await harness.render(
            ["Vlozena.md", "../x.pdf", "%2e%2e/x.pdf"].map {
                "<div class=\"embed-pdf\" data-src=\"note62://vault/\($0)\"></div>\n"
            }.joined(separator: "\n"),
            note: "F.md")
        #expect(
            harness.number(await harness.js("return document.querySelectorAll('iframe').length")) == 0,
            "forged placeholders create no frame")
        harness.controller.environment = PreviewEnvironment(links: [
            "doc.pdf": PreviewLinkTarget(path: "attachments/doc.pdf")
        ]
        )
        try await harness.render("![[doc.pdf#page=2]]\n", note: "F.md")
        let frame =
            await harness.js(
                "const f = document.querySelector('iframe'); return f ? f.hasAttribute('sandbox') + ' ' + f.getAttribute('src') : 'none'"
            ) as? String
        #expect(frame == "false note62://vault/attachments/doc.pdf#page=2", "\(frame ?? "?")")
    }

    @Test func vaultImagesLoadThroughTheScheme() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        harness.controller.environment = PreviewEnvironment(links: [
            "logo.svg": PreviewLinkTarget(path: "attachments/logo.svg"),
            "pic.png": PreviewLinkTarget(path: "attachments/pic.png"),
        ])
        try await harness.render("![[logo.svg]] ![[pic.png|200]] ![rel](attachments/pic.png)", note: "Uvod.md")
        await harness.sleep(0.5)
        let images =
            await harness.js("return Array.from(document.images).map(i => i.complete && i.naturalWidth > 0)") as? [Bool]
            ?? []
        #expect(images == [true, true, true], "\(images)")
        #expect(harness.controller.consoleMessages.isEmpty, "\(harness.controller.consoleMessages)")
    }

    // MARK: scrolling

    @Test func contentStaysInPlaceWhenAParagraphIsInsertedAbove() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let long = (0..<300).map {
            Self.chapter($0)
        }.joined(separator: "\n")
        try await harness.render(long, note: "L.md")
        _ = await harness.js(
            """
            const h = document.getElementById('nadpis-150'); window.scrollTo(0, h.offsetTop - 120); h.__kept = true;
            window.__y0 = h.getBoundingClientRect().top; return 1
            """
        )
        await harness.sleep(0.3)
        let report = try await harness.render("Nový první odstavec.\n\n" + long, note: "L.md")
        #expect(report.mode == "incremental", "\(report.mode)")
        let kept = await harness.js("return document.getElementById('nadpis-150').__kept === true") as? Bool
        let delta = harness.number(
            await harness.js("return document.getElementById('nadpis-150').getBoundingClientRect().top - window.__y0"))
        #expect(kept == true, "elements outside the changed window keep their identity")
        #expect(abs(delta) < 1.5, "scroll anchor: delta \(delta) px")
        #expect(await harness.pageMatchesFreshRender())
    }

    @Test func scrollSyncRoundTripsThroughSourceLines() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let long = (0..<300).map {
            Self.chapter($0)
        }.joined(separator: "\n")
        try await harness.render(long, note: "L.md")
        var worst = 0.0
        for target in [10.0, 123.0, 400.0, 777.0] {
            harness.controller.scroll(toLine: target)
            await harness.sleep(0.3)  // iOS applies window.scrollTo asynchronously
            let back = await harness.controller.firstVisibleLine() ?? .nan
            worst = max(worst, abs(back - target))
        }
        #expect(worst <= 2, "scrollToLine/firstVisibleLine round trip: max deviation \(worst) lines")
    }

    @Test func scrollReportsEchoedFromOurOwnScrollingAreDropped() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        harness.controller.scroll(toLine: 4)
        harness.controller.handle(.scrolled(line: 4))
        #expect(harness.scrolls.isEmpty, "a report right after scroll(toLine:) is the echo of it")
        harness.controller.handle(.scrolled(line: 4))  // still inside the window
        #expect(harness.scrolls.isEmpty)
        await harness.sleep(PreviewController.scrollEchoWindow + 0.1)
        harness.controller.handle(.scrolled(line: 7))
        #expect(harness.scrolls == [7])
        harness.controller.scroll(toLine: .nan)  // refused, does not start a window
        harness.controller.handle(.scrolled(line: 8))
        #expect(harness.scrolls == [7, 8])
    }

    @Test func tasksBlockShowsTheIndexAndItsCirclesReachTheHost() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let block = "view: tag\ntag: kolo"
        let item = PreviewTaskItem(
            state: "open", text: "Promazat řetěz", path: "Projects/Kolo.md", line: 7,
            source: "- [ ] Promazat řetěz @2026-12-11 #kolo", note: "Kolo", due: "2026-12-11", isOverdue: true,
            priority: 1, repeatText: "every week", group: "Dnes")
        harness.controller.environment = PreviewEnvironment(
            taskViews: [
                PreviewTaskView.key(forBlock: block): PreviewTaskView(items: [item]),
                PreviewTaskView.key(forBlock: "foo: 1"): PreviewTaskView(error: "unknown key"),
            ])
        try await harness.render("```tasks\n\(block)\n```\n\n```tasks\nfoo: 1\n```\n", note: "N.md")
        let text =
            await harness.js(
                "return [...document.querySelectorAll('.tasks-block')].map((b) => b.textContent).join('|')") as? String
        #expect(text?.contains("Promazat řetěz") == true && text?.contains("every week") == true, "\(text ?? "")")
        #expect(text?.contains("unknown key") == true, "\(text ?? "")")

        _ = await harness.js("document.querySelector('.tasks-view button.task-circle').click(); return 1")
        await harness.sleep(0.15)
        #expect(harness.toggled.isEmpty, "a task of a view is not a task of this note")
        #expect(harness.toggledInNotes.count == 1)
        #expect(harness.toggledInNotes.first?.path == "Projects/Kolo.md" && harness.toggledInNotes.first?.line == 7)
        #expect(harness.toggledInNotes.first?.source == "- [ ] Promazat řetěz @2026-12-11 #kolo")
    }

    @Test func viewBlockIsDrawnFromTheHostAndAnswersClicksFromWhatTheHostSupplied() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let body = "type: table\ncolumns: [title, status]"
        let evil = "<img src=x onerror=alert(1)>"
        let table = PreviewViewBlock.Table(
            columns: [.init(label: "title", isNumeric: false), .init(label: "status", isNumeric: false)],
            groups: [
                .init(
                    title: nil, count: 2,
                    rows: [
                        .init(note: 0, title: "Kolo", cells: ["Kolo", "idea"]),
                        .init(note: 1, title: evil, cells: [evil, "active"]),
                    ], totals: nil)
            ], totals: nil, rowCount: 2)
        harness.controller.environment = PreviewEnvironment(
            viewBlocks: [
                PreviewTaskView.key(forBlock: body): PreviewViewBlock(
                    content: .table(table), notes: ["P/Kolo.md", "P/Zahrada.md"], savedName: "Projekty"),
                PreviewTaskView.key(forBlock: "type: tabel"): PreviewViewBlock(error: "1:7: invalid value"),
            ])
        try await harness.render("```view\n\(body)\n```\n\n```view\ntype: tabel\n```\n", note: "N.md")
        let page =
            await harness.js(
                "return [...document.querySelectorAll('.view-block')].map((b) => b.textContent).join('|')") as? String
        #expect(page?.contains("Kolo") == true && page?.contains("Projekty") == true, "\(page ?? "")")
        #expect(page?.contains("1:7: invalid value") == true, "\(page ?? "")")
        // text from a note or a property never becomes an element
        let images = await harness.js("return document.querySelectorAll('.view-block img').length") as? Int
        #expect(images == 0)
        let rows = await harness.js("return document.querySelectorAll('.view-grid tbody tr').length") as? Int
        #expect(rows == 2)

        _ = await harness.js("document.querySelectorAll('a.view-note')[1].click(); return 1")
        await harness.sleep(0.15)
        #expect(harness.opened.map(\.path) == ["P/Zahrada.md"], "the path is the one the host supplied")
        _ = await harness.js("document.querySelector('button.view-open').click(); return 1")
        await harness.sleep(0.15)
        #expect(harness.openedViewBlocks == [PreviewTaskView.key(forBlock: body)])
    }

    @Test func rawHTMLCannotForgeAViewBlockClick() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let forged =
            "<a class=\"view-note\" data-view-note=\"0\" data-path=\"Secret.md\" href=\"#\">x</a>"
            + "<div class=\"view-block\" data-view-block=\"nothing\"><a class=\"view-note\" data-view-note=\"0\" "
            + "data-path=\"Secret.md\" href=\"#\">y</a><button type=\"button\" class=\"view-open\">z</button></div>\n"
        try await harness.render(forged, note: "N.md")
        _ = await harness.js("document.querySelectorAll('a.view-note').forEach((a) => a.click()); return 1")
        _ = await harness.js("document.querySelector('button.view-open').click(); return 1")
        await harness.sleep(0.15)
        #expect(harness.opened.isEmpty, "only a block of the host can open a note")
        #expect(harness.openedViewBlocks.isEmpty)
    }

    @Test func rawHTMLCannotForgeATaskOfAnotherNote() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let forged =
            "<ul class=\"tasks-view\"><li class=\"task\" data-task-path=\"Secret.md\" data-task-line=\"0\" "
            + "data-task-source=\"- [ ] a\" data-task-block=\"view: today\" data-task-index=\"0\">"
            + "<button type=\"button\" class=\"task-circle\" data-state=\"open\"></button></li></ul>\n"
        try await harness.render(forged, note: "N.md")
        _ = await harness.js("document.querySelector('.tasks-view button.task-circle').click(); return 1")
        await harness.sleep(0.15)
        #expect(harness.toggledInNotes.isEmpty, "only what the host supplied for a block can be toggled")
    }
}
