import { describe, expect, it } from "vitest";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { CALLOUT_COLORS, CALLOUT_DEFAULTS } from "../src/plugins/callouts.js";
import { CALLOUT_ICONS } from "../src/plugins/callout-icons.js";
import { render, renderNote } from "./helpers.js";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");

const count = (html, re) => (html.match(re) || []).length;

describe("callouts", () => {
  const html = renderNote("format/Callouty.md");
  it("renders all ten types", () => {
    for (const t of ["note", "info", "tip", "success", "question", "warning", "danger", "bug", "example", "quote"]) {
      expect(html).toContain(`callout callout-${t}`);
    }
  });
  it("maps aliases", () => {
    expect(html).toMatch(/callout-tip" data-callout="hint"/);
    expect(html).toMatch(/callout-danger" data-callout="error"/);
    expect(html).toMatch(/callout-success" data-callout="check"/);
    expect(html).toMatch(/callout-question" data-callout="faq"/);
    expect(html).toMatch(/callout-info" data-callout="todo"/); // docs/02: todo -> info
  });
  it("folds with - and + using <details>", () => {
    expect(html).toMatch(/<details class="callout callout-tip" data-callout="tip"[^>]*>\s*<summary class="callout-title">(?:<svg[^>]*>.*?<\/svg>)?Sbalený callout/);
    expect(html).toMatch(/<details class="callout callout-warning" data-callout="warning" data-callout-color="orange" open/);
  });
  it("derives a title from the type, unknown type renders as note with its name", () => {
    expect(html).toMatch(/callout-note" data-callout="note"[^>]*>\s*<summary class="callout-title" data-generated="">(?:<svg[^>]*>.*?<\/svg>)?Note</); // [!note]- without title
    expect(html).toMatch(/callout-note" data-callout="neznamy"[^>]*>\s*<div class="callout-title">Neznámý typ/);
    expect(render("> [!foo]\n> x")).toMatch(/callout-note" data-callout="foo"[\s\S]*callout-title" data-generated="">foo</);
  });
  it("has the types you and agent for a conversation with the agent", () => {
    expect(render("> [!you]\n> a")).toMatch(/callout-you" data-callout="you" data-callout-color="blue"[\s\S]*callout-icon[\s\S]*You</);
    expect(render("> [!agent]\n> a")).toMatch(/callout-agent" data-callout="agent" data-callout-color="purple"[\s\S]*callout-icon[\s\S]*Agent</);
    expect(render("> [!YOU]\n> a")).toContain("callout-you");
  });
  it("type is case-insensitive", () => {
    expect(html).toContain('callout callout-warning" data-callout="warning"');
  });
  it("supports nested callouts, markup and tasks inside", () => {
    expect(count(html, /class="callout /g)).toBeGreaterThan(20);
    expect(html).toMatch(/Vnořený callout/);
    expect(html).toMatch(/<li class="task task-open"[^>]*>.*Úkol uvnitř calloutu/);
  });
  it("plain quotes are no callouts", () => {
    const h = render("> Obyčejná citace [!note] uprostřed.");
    expect(h).toContain("<blockquote");
    expect(h).not.toContain("callout");
  });
  it("uses localised labels from env", () => {
    expect(render("> [!tip]\n> x", { labels: { "callout.tip": "Tip (cs)" } })).toContain("Tip (cs)");
  });
});

describe("wikilinks and embeds", () => {
  const links = { "Servis kola": "Projects/Kolo/Servis kola.md", Plan: { path: "Projects/Kolo/Plan.md", ambiguous: true }, "foto.png": "a/foto.png", "doc.pdf": "doc.pdf" };
  it("resolves via env.links, alias, fragment and block", () => {
    const h = render("[[Servis kola|oprava]] [[Servis kola#Hlava]] [[Servis kola#^id]]", { links });
    expect(h).toContain('href="note62://vault/Projects/Kolo/Servis%20kola.md"');
    expect(h).toContain(">oprava</a>");
    expect(h).toContain('data-fragment="Hlava"');
    expect(h).toContain('data-fragment="^id"');
  });
  it("marks unresolved and ambiguous", () => {
    const h = render("[[Nic]] [[Plan]]", { links });
    expect(h).toMatch(/class="wikilink unresolved" data-target="Nic"/);
    expect(h).toMatch(/class="wikilink ambiguous"/);
  });
  it("trims spaces and handles table-escaped pipe", () => {
    const h = render("| a |\n|---|\n| [[ Servis kola \\| text ]] |", { links });
    expect(h).toContain(">text</a>");
    expect(h).toContain('data-target="Servis kola"');
  });
  it("[[]] stays text, escaped and code are not links", () => {
    const h = render("[[]] \\[[Servis kola]] `[[Servis kola]]`\n\n```\n[[Servis kola]]\n```", { links });
    expect(h).toContain("[[]]");
    expect(count(h, /class="wikilink/g)).toBe(0);
  });
  it("links to own heading and block via anchors", () => {
    const h = render("[[#Můj nadpis]] [[#^abc]]\n\n## Můj nadpis\n\nText ^abc");
    expect(h).toContain('href="#můj-nadpis"');
    expect(h).toContain('href="#block-abc"');
    expect(h).toContain('id="block-abc"');
    expect(h).toContain('id="můj-nadpis"');
  });
  it("embeds images with width, pdf with page, other files as links", () => {
    expect(render("![[foto.png|300]]", { links })).toMatch(/<img class="embed" src="note62:\/\/vault\/a\/foto.png"[^>]*width="300"/);
    expect(render("![[doc.pdf#page=3]]", { links })).toMatch(/class="embed-pdf" data-src="note62:\/\/vault\/doc.pdf" data-page="3"/);
    expect(render("![[x.zip]]", { links: { "x.zip": "x.zip" } })).toContain('class="embed-file"');
    expect(render("![[chybi.png]]", { links })).toContain("wikilink unresolved embed");
  });
  it("transclusion stops on cycles and at depth 3", () => {
    const h = renderNote("format/Embedy.md");
    expect(h).toContain("Cyklus: A vkládá B");
    expect(h).toMatch(/transclusion limit[^>]*data-path="format\/Transkluze A.md"/);
    expect(h).toContain("Hloubka 3");
    expect(h).toMatch(/transclusion limit[^>]*data-path="format\/Transkluze hloubka 4.md"/);
    expect(h).not.toContain("<h1>Hloubka 4");
  });
  it("transcluded sections: heading and block", () => {
    const h = renderNote("format/Embedy.md");
    expect(h).toMatch(/data-title="Servis kola"><h2 id="embed-\d+-výměna-řetězu">Výměna řetězu<\/h2>/);
    const b = render("![[N#^blk]]", { links: { N: "n.md" }, notes: { "n.md": "Intro\n\nOdstavec ^blk\n\nJiný" } });
    expect(b).toContain("Odstavec");
    expect(b).not.toContain("Intro");
  });
  it("links inside a transcluded note resolve relative to that note, not the including one", () => {
    const h = render("[[Local]] ![[B/Embed]]", {
      links: { Local: "A/Local.md", "B/Embed": "B/Embed.md" },
      noteLinks: { "B/Embed.md": { Local: "B/Local.md" } },
      notes: { "B/Embed.md": "Vložená [[Local]]" },
    });
    expect(h).toContain('href="note62://vault/A/Local.md"');
    expect(h).toContain('href="note62://vault/B/Local.md"');
  });
  it("transcluded content has no data-line (own numbering)", () => {
    const h = render("![[N]]", { links: { N: "n.md" }, notes: { "n.md": "# T\n\ntext" } });
    expect(h).toMatch(/transclusion[^>]*><h1 id="embed-\d+-t">T<\/h1>/);
  });
});

describe("pdf frame sources", () => {
  it("accepts only .pdf files inside the vault", async () => {
    const { safePdfURL } = await import("../src/util.js");
    expect(safePdfURL("note62://vault/a/b%20c.pdf", "3")).toBe("note62://vault/a/b%20c.pdf#page=3");
    expect(safePdfURL("note62://vault/x.PDF", "")).toBe("note62://vault/x.PDF");
    for (const bad of ["note62://vault/evil.html", "note62://vault/a.svg", "note62://app/x.pdf", "https://x/a.pdf", "note62://vault/../a.pdf", "note62://vault/%2e%2e/a.pdf", "note62://vault/a%2Fb.pdf", "note62://vault/a.pdf?x=1", "note62://vault/a.pdf#x", ""]) {
      expect(safePdfURL(bad, "")).toBeNull();
    }
    expect(safePdfURL("note62://vault/a.pdf", "1;evil")).toBe("note62://vault/a.pdf");
  });
});

describe("tasks", () => {
  const li = (h) => h.match(/<li class="task[^>]*>.*<\/li>/g) || [];
  it("five states with data-line", () => {
    const h = render("- [ ] a\n- [@] b\n- [x] c\n- [X] d\n- [-] e\n- [~] f\n");
    expect(h).toMatch(/task-open" data-task="open" data-line="0"/);
    expect(h).toMatch(/task-progress" data-task="progress" data-line="1"/);
    expect(count(h, /class="task task-done"/g)).toBe(2); // [x] and [X]
    expect(h).toMatch(/task-cancelled" data-task="cancelled" data-line="4"/);
    expect(h).toMatch(/task-postponed" data-task="postponed" data-line="5"/);
    expect(count(h, /class="task-circle"/g)).toBe(6);
  });
  it("tokens in any order, first date only, chips", () => {
    const h = render("- [ ] Obráceně #kolo every week !!! @2026-12-11 09:30\n");
    expect(h).toContain('data-date="2026-12-11" data-time="09:30">2026-12-11 09:30');
    expect(h).toContain("chip-priority p3");
    expect(h).toContain("chip-repeat");
    expect(h).toContain('data-tag="kolo"');
  });
  it("edge cases from docs/07", () => {
    const h = li(render(["- [ ] a @petr", "- [ ] b @2026-12-11x", "- [ ] c @2026-12-11  09:30", "- [ ] d !!!! Hurá!", "- [ ] e @2026-12-11 @2026-12-12", "- [ ] f every 2", "- [ ] g @2026-12-11 9:30", ""].join("\n"))).join("\n");
    expect(h).not.toMatch(/a <span class="chip chip-date"/);
    expect((h.match(/b .*<\/li>/) || [""])[0]).not.toContain("chip-date");
    expect(h).toMatch(/c <span class="chip chip-date" data-date="2026-12-11">2026-12-11<\/span>  09:30/); // two spaces: time is text
    expect((h.match(/d .*<\/li>/) || [""])[0]).not.toContain("chip-priority");
    expect(count((h.match(/e .*<\/li>/) || [""])[0], /chip-date/g)).toBe(1);
    expect((h.match(/f .*<\/li>/) || [""])[0]).not.toContain("chip-repeat");
    expect(h).toContain("2026-12-11 09:30"); // 9:30 -> 09:30
  });
  it("tasks inside quotes are tasks, in code and comments they are not", () => {
    const h = renderNote("tasks/Okrajove pripady.md");
    expect(h).toMatch(/<blockquote[^>]*>\s*<ul[^>]*>\s*<li class="task task-open"[^>]*>.*Úkol v citaci/);
    expect(h).not.toContain("Příklad v kódu</li>");
    expect(h).not.toContain("Skrytý úkol");
    expect(h).toMatch(/<pre[^>]*><code class="language-markdown">- \[ \] Příklad v kódu/);
  });
  it("block id on a task item", () => {
    const h = renderNote("tasks/Okrajove pripady.md");
    expect(h).toMatch(/<li class="task task-open" data-task="open" id="block-kolo-servis"/);
    expect(h).toContain("ID uprostřed ^neni-id a pokračování textu");
  });
  it("nested subtasks keep their own lines", () => {
    const h = render("- [ ] a\n  - [x] b\n  - [ ] c\n");
    expect(h).toMatch(/data-line="1"[^>]*>.*b/);
    expect(h).toMatch(/data-line="2"[^>]*>.*c/);
  });
  it("tasks block uses env.taskViews when given", () => {
    const h = render("```tasks\nview: today\n```\n", { taskViews: { today: [{ text: "Zavolat", state: "open" }] } });
    expect(h).toContain("tasks-view");
    expect(h).toContain("Zavolat");
    expect(render("```tasks\nview: today\n```\n")).toContain("tasks-block");
  });
  it("tasks block is found by the text of the block and shows the tasks of the index", () => {
    const item = { state: "progress", text: "Zavolat <b>", path: "Projects/A.md", line: 4, source: "- [@] Zavolat", due: "2026-12-11 09:30", overdue: true, priority: 2, repeat: "every week", note: "A", group: "Po termínu" };
    const h = render("```tasks\nview: tag\n  tag: kolo\n```\n", { taskViews: { "view: tag\ntag: kolo": { items: [item, { ...item, state: "done", group: "Dnes" }] } } });
    expect(h).toContain('<div class="tasks-group">Po termínu</div>');
    expect(h).toContain('<div class="tasks-group">Dnes</div>');
    expect(h).toContain('data-task-block="view: tag\ntag: kolo" data-task-index="0"');
    // the note, line and source of a task are looked up from what Swift supplied, not written into the page
    expect(h).not.toContain("data-task-path");
    expect(h).not.toContain("data-task-source");
    expect(h).toContain("Zavolat &lt;b&gt;");
    expect(h).toContain("chip-date overdue");
    // hydration recomputes the overdue mark from the date-only attribute, so it must be there
    expect(h).toContain('class="chip chip-date overdue" data-date="2026-12-11" data-time="09:30">2026-12-11 09:30');
    expect(h).toContain("chip-priority p2");
    expect(h).toContain("chip-repeat");
    expect(h).toMatch(/<button type="button" class="task-circle" data-state="progress"/);
    expect(h).toContain('class="wikilink task-note"');
    // the source link carries the line of the task, so the note opens there
    expect(h).toContain('data-task-line="4"');
  });
  it("tasks block shows the error of the query and an empty list", () => {
    expect(render("```tasks\nfoo: 1\n```\n", { taskViews: { "foo: 1": { error: "unknown key" } }, labels: { tasksError: "Chyba" } })).toContain("Chyba: unknown key");
    expect(render("```tasks\nview: done\n```\n", { taskViews: { "view: done": { items: [] } }, labels: { tasksEmpty: "Nic" } })).toContain("Nic");
  });
});

describe("comments", () => {
  it("hides inline and block comments", () => {
    const h = renderNote("format/Dalsi prvky.md");
    expect(h).toContain("Viditelný text  pokračuje.");
    expect(h).not.toContain("skrytý text");
    expect(h).not.toContain("Víceřádkový");
    expect(h).not.toContain("skrytým úkolem");
  });
  it("unclosed stays visible", () => {
    expect(render("Nezakončený %% komentář")).toContain("%% komentář");
    expect(render("%% jen začátek\n\ntext")).toContain("%% jen začátek");
  });
  it("comment does not hide tags and links (they are not parsed)", () => {
    const h = render("%%\n[[Servis]] #tag\n%%\n\nA");
    expect(h).not.toContain("tag");
  });
});

describe("toc, anchors, math, mark, footnotes, badges, tags", () => {
  const html = renderNote("format/Dalsi prvky.md");
  it("expands ${toc} only on its own line", () => {
    expect(count(html, /<nav class="table-of-contents"/g)).toBe(1);
    expect(html).toContain("<code>${toc}</code> uprostřed věty ${toc} nebo");
    expect(html).toMatch(/<nav class="table-of-contents"><ul><li><a href="#obsah-toc">/);
    expect(render("${toc} text\n\n# A\n")).not.toContain("<nav");
  });
  it("toc links match heading ids", () => {
    for (const m of html.matchAll(/<a href="#([^"]+)">/g)) expect(html).toContain(`id="${m[1]}"`);
  });
  it("math: inline, block, dollars with spaces, invalid", () => {
    expect(html).toContain('class="katex"');
    expect(html).toContain('class="katex-block"');
    expect(html).toContain("katex-error");
    expect(html).toContain("(dolary s mezerami nejsou matematika)");
    expect(render("Cena $5 a $6")).not.toContain("katex");
    expect(render("Cena je 5 $ a 7 $ (dolary).")).not.toContain("katex");
    expect(render("Vzorec $ x $ a $y$")).toContain("katex");
  });
  it("mark, footnotes", () => {
    expect(html).toContain("<mark>zvýrazněné slovo</mark>");
    expect(html).toContain("==zvýraznění zůstane textem");
    expect(html).toContain("a == b se nezvýrazňuje");
    expect(html).toContain('class="footnote-ref"');
    expect(html).toContain("[^chybi]");
  });
  it("badges", () => {
    const h = renderNote("format/Badge.md");
    for (const c of ["gray", "blue", "green", "yellow", "orange", "red", "purple"]) expect(h).toContain(`badge-${c}`);
    expect(h).toMatch(/badge-gray">růžová/); // unknown colour
    expect(h).toMatch(/badge-red">dvě/); // first colour wins
    expect(h).toMatch(/badge-green">zelená/); // class order irrelevant
    expect(h).toContain('<span class="jina-trida">text</span>');
    expect(h).toContain("Escapované: [text]{.badge .green}");
    expect(h).toContain('id="stav-hotovo"'); // heading slug without the {.badge} text
  });
  it("a span never takes the classes of a callout", () => {
    const h = render("[Claude: fake]{.callout .callout-agent} [x]{.callout-title .mine} [y]{.callout}");
    expect(h).not.toMatch(/class="[^"]*callout/);
    expect(h).toContain('<span class="mine">x</span>');
    expect(h).toContain("<span>y</span>");
  });
  it("tags: hex colours, numbers, urls", () => {
    const h = renderNote("format/Tagy.md");
    expect(h).toContain('data-tag="face"');
    expect(h).not.toContain('data-tag="ff0000"');
    expect(h).not.toContain('data-tag="1f6feb"');
    expect(h).not.toContain('data-tag="2026"');
    expect(h).toContain("https://example.com/strana#sekce");
    expect(h).toContain("C#, a#b");
    expect(h).toContain('data-tag="oblast/dilna"');
  });
});

describe("tables", () => {
  const h = renderNote("format/Tabulky.md");
  it("colspan and rowspan (multimd-table)", () => {
    expect(h).toContain('<th colspan="2"');
    expect(h).toContain('<td colspan="2"');
    expect(h).toContain('<td rowspan="3"');
    expect(h).toMatch(/<td rowspan="2"[^>]*>1<\/td>\s*<td colspan="2"[^>]*>2<\/td>/);
  });
  it("alignment and cell content", () => {
    expect(h).toContain('style="text-align:right"');
    expect(h).toContain("<code>a \\| b</code>");
    expect(h).toContain("badge-green");
  });
});

describe("data-line", () => {
  it("equals the source line of the block, also after frontmatter, BOM and CRLF", () => {
    const body = "# A\n\ntext\n\n## B\n\n- x\n- y\n";
    const plain = render(body);
    expect(plain).toMatch(/<h1[^>]*data-line="0"/);
    expect(plain).toMatch(/<h2[^>]*data-line="4"/);
    const fm = render("---\ntags: [a]\n---\n" + body);
    expect(fm).toMatch(/<h1[^>]*data-line="3"/);
    expect(fm).toMatch(/<h2[^>]*data-line="7"/);
    expect(render("﻿" + body.replace(/\n/g, "\r\n"))).toMatch(/<h2[^>]*data-line="4"/);
    expect(render(body)).toMatch(/<li data-line="6"/);
    expect(render(body)).toMatch(/<li data-line="7"/);
  });
  it("fences, tables, quotes and math carry it", () => {
    const h = render("a\n\n```js\nx\n```\n\n| a |\n|---|\n| b |\n\n> q\n\n$$\nx\n$$\n");
    expect(h).toMatch(/<pre data-line="2" data-line-end="5" data-fence>/);
    expect(h).toMatch(/<table data-line="6"/);
    expect(h).toMatch(/<blockquote data-line="10"/);
    expect(h).toMatch(/class="katex-block"/);
    expect(h).toMatch(/data-line="12"/);
  });
});

describe("frontmatter and odd files", () => {
  it("does not show the properties (they are in the right panel)", () => {
    const h = renderNote("format/Frontmatter.md");
    expect(h).not.toContain("<details");
    expect(h).not.toContain("<hr");
  });
  it("empty, BOM, CRLF, no trailing newline, invalid frontmatter do not throw", () => {
    for (const n of ["Prazdna", "BOM", "CRLF", "Bez koncoveho radku", "Frontmatter neplatny", "Frontmatter minimalni", "Bez frontmatteru"]) {
      expect(() => renderNote(`format/${n}.md`)).not.toThrow();
    }
    expect(renderNote("format/Frontmatter neplatny.md")).not.toContain("[kolo, servis"); // not shown either
  });
  it("relative links and images resolve against the note folder and never leave the vault", () => {
    const h = render("[a](../x/y%20z.md#H) ![i](p.png) [out](../../../etc/passwd)", { notePath: "A/B/N.md" });
    expect(h).toContain('href="note62://vault/A/x/y%20z.md"');
    expect(h).toContain('data-path="A/x/y z.md"');
    expect(h).toContain('src="note62://vault/A/B/p.png"');
    expect(h).toContain('<a href="#" class="md-link outside">');
  });
});

describe("bare addresses (docs/02, GFM extended autolinks)", () => {
  it("links http(s) addresses, www. and e-mail addresses", () => {
    expect(render("see https://e.com/a?b=1 now")).toMatch(/<a href="https:\/\/e\.com\/a\?b=1"[^>]*>https:\/\/e\.com\/a\?b=1<\/a> now/);
    expect(render("www.example.org/x.")).toMatch(/<a href="http:\/\/www\.example\.org\/x"[^>]*>www\.example\.org\/x<\/a>\./);
    expect(render("write to a.b@example.cz.")).toMatch(/<a href="mailto:a\.b@example\.cz"[^>]*>a\.b@example\.cz<\/a>\./);
  });
  it("does not link file names, bare hosts or //host", () => {
    expect(render("see README.md and example.com and //host.org/x")).not.toContain("<a ");
  });
  it("keeps the fragment of an address out of the tags and leaves code alone", () => {
    const html = render("https://e.com/a#sec and `https://e.com` and [t](https://e.org)");
    expect(count(html, /<a /g)).toBe(2);
    expect(html).not.toContain("tag");
    expect(html).toContain("<code>https://e.com</code>");
  });
});

describe("what the editor (MarkdownKit) must read the same way", () => {
  it("links only http, https and ftp schemes", () => {
    const html = render("ftp://a.b/c FTP://d.e gopher://g.h ws://w.x file:///y");
    expect(count(html, /<a /g)).toBe(2);
  });
  it("footnote names are literal and case sensitive", () => {
    expect(render("a[^A]\n\n[^a]: n\n")).not.toContain("footnote-ref");
    expect(render("a[^a\\b] [^a[b]\n\n[^a\\b]: n\n[^a[b]: m\n")).toMatch(/footnote-ref[\s\S]*footnote-ref/);
    expect(render("a[^a b]\n\n[^a b]: n\n")).not.toContain("footnote-ref");
  });
  it("link labels fold case and white space but are not Unicode normalized", () => {
    expect(render("[é]\n\n[É]: /u\n")).toContain("<a ");
    expect(render("[a  b]\n\n[A B]: /u\n")).toContain("<a ");
    expect(render("[é]\n\n[é]: /u\n")).not.toContain("<a ");
  });
  it("makes the heading of a setext heading from every line of the paragraph", () => {
    expect(render("a\nb\n---\n")).toMatch(/<h2 id="a-b"[^>]*>a<br>\s*b<\/h2>/);
    expect(render("a\nb\n---\n", { strictLineBreaks: true })).toMatch(/<h2 id="a-b"[^>]*>a\s+b<\/h2>/);
  });
});

describe("what the editor reads the same way, part two (#181 second review)", () => {
  it("links the table of contents by the id of the heading and with its text", () => {
    const html = render("${toc}\n\n## x\n\na\nb\n---\n\n## x\n");
    expect(html).toMatch(/<h2 id="a-b"/);
    expect(html).toContain('href="#a-b"');
    expect(html).not.toContain('href="#ab"');
    expect(html).toContain(">a b</a>");
    expect(html).toContain('href="#x"');
    expect(html).toContain('href="#x-1"');
    // Headings of level 1 are not in the table (level: 2) but still shift nothing.
    expect(render("${toc}\n\n# t\n\n## a\n")).toMatch(/<a href="#a">a<\/a>/);
  });
  it("makes display math only of a closed block that starts with exactly two dollars", () => {
    expect(count(render("$$\nx\n$$\n"), /katex-display/g)).toBe(1);
    expect(count(render("$$x$$\n"), /katex-display/g)).toBe(1);
    expect(count(render("$$x$$  \n\ntext\n\n$$ y\n"), /katex-display/g)).toBe(1);
    // unclosed: text, and the rest of the note stays what it is
    const unclosed = render("$$ x\n\n# Nadpis\n\n- [ ] úkol\n");
    expect(unclosed).not.toContain("katex");
    expect(unclosed).toContain("<h1");
    expect(unclosed).toContain("úkol");
    // `$$$` is no opening, `$$x$$ y` is not a block (the formulas in it are inline)
    expect(render("$$$\nx\n$$\n")).not.toContain("katex-display");
    expect(render("$$x$$ y\n\nz\n\n$$\n")).toContain("katex");
    expect(render("a\n$$ x\n")).not.toContain("katex");
    // closed inside a list item and in a quote only
    expect(count(render("- $$\n  x\n  $$\n"), /katex-display/g)).toBe(1);
    expect(render("- $$ x\n\n  $$\n")).toContain("katex-display");
    expect(render("> $$ x\n\ny $$\n")).not.toContain("katex-display");
  });
  it("closes display math in the container of its opening line", () => {
    // `$$` at the left margin after `- $$` is no lazy line of the item: it opens a block of its own, which the
    // next `$$` closes, so the task in between is math and only the one after it is a task (as in the editor).
    const html = render("- $$\n$$\n- [ ] inner\n  $$\n- [ ] outside\n");
    expect(count(html, /katex-display/g)).toBe(1);
    expect(count(html, /class="task task-open"/g)).toBe(1);
    expect(html).toContain("outside");
    expect(html).toMatch(/<li data-line="0" data-line-end="1">\$\$<\/li>/);
    // a closing `$$` of the same item still closes
    expect(count(render("- $$\n  x\n  $$\n- [ ] t\n"), /katex-display/g)).toBe(1);
  });
  it("keeps Note62 syntax out of the link definitions", () => {
    expect(render("[Zdroj]: [[Kniha]]\n")).toContain("wikilink");
    expect(render("[Zdroj]: ![[obr.png]]\n")).toMatch(/obr\.png/);
    expect(render("- [x]: hotovo\n")).toContain("hotovo");
    expect(render("[x]: #projekt\n\n[x]\n")).toContain('href="#projekt"');
    expect(render("[a]: /u %%x%%\n\n[a]\n")).not.toContain('data-path="u"');
    expect(render("[a]: /u\n\n[a]\n")).toContain('data-path="u"');
  });
});

describe("callout name, color and icon", () => {
  const icon = (h) => (h.match(/<svg class="callout-icon"/g) || []).length;
  const color = (h) => /data-callout-color="(\w+)"/.exec(h)[1];
  const title = (h) => />([^<>]*)<\/(?:div|summary)>\s*<div class="callout-content"/.exec(h)[1];

  it("a built-in type has its color and icon without attributes", () => {
    const h = render("> [!tip]\n> x");
    expect(color(h)).toBe("green");
    expect(icon(h)).toBe(1);
    expect(h).toContain("callout-tip");
  });
  it("{} and a color alone mean no icon", () => {
    for (const note of ["> [!tip]{}\n> x", "> [!tip]{.blue}\n> x"]) expect(icon(render(note))).toBe(0);
    expect(color(render("> [!tip]{}\n> x"))).toBe("green");
    expect(color(render("> [!tip]{.blue}\n> x"))).toBe("blue");
  });
  it("an icon in {} is the only icon and keeps the default color", () => {
    const h = render("> [!tip]{.home}\n> x");
    expect(icon(h)).toBe(1);
    expect(h).toContain("M15 21v-8"); // the shape of Lucide `home`
    expect(h).not.toContain("M15 14c.2-1"); // not the lightbulb of tip
    expect(color(h)).toBe("green");
  });
  it("the order of the classes does not matter, and a space instead of the dot between them is fine", () => {
    for (const attrs of ["{.blue.home}", "{.home.blue}", "{.blue .home}", "{ .home  .blue }", "{.blue.home.red.star}"]) {
      const h = render(`> [!tip]${attrs}\n> x`);
      expect(color(h)).toBe("blue");
      expect(h).toContain("M15 21v-8");
      expect(h).not.toContain("M11.525 2.295"); // the star
    }
  });
  it("an unknown class is ignored and the braces are never shown", () => {
    const h = render("> [!note]{.nesmysl.red.neznama}\n> x");
    expect(color(h)).toBe("red");
    expect(icon(h)).toBe(0);
    expect(h).not.toContain("{");
    expect(h).not.toContain("nesmysl");
  });
  it("a custom name with spaces and diacritics is a callout: note color, no icon, title as written", () => {
    const h = render("> [!Trhni si]\n> x");
    expect(h).toContain("callout-note");
    expect(color(h)).toBe("blue");
    expect(icon(h)).toBe(0);
    expect(title(h)).toBe("Trhni si");
    expect(title(render("> [!Něco]{.red.home}\n> x"))).toBe("Něco");
  });
  it("a custom name with attributes, fold sign and title in this order", () => {
    const h = render("> [!Něco]{.red.home}- Nadpis\n> x");
    expect(h).toMatch(/<details class="callout callout-note" data-callout="něco" data-callout-color="red"/);
    expect(h).not.toContain(" open");
    expect(title(h)).toBe("Nadpis");
    expect(icon(h)).toBe(1);
    expect(render("> [!Něco]{.red}+ T\n> x")).toContain(" open");
  });
  it("built-in names are found regardless of case, a custom name keeps its case in the title", () => {
    expect(render("> [!TIP]\n> x")).toContain("callout-tip");
    expect(title(render("> [!MůjTyp]\n> x"))).toBe("MůjTyp");
  });
  it("is not a callout without a space or the end of the line behind the marker, or with an empty name", () => {
    for (const src of ["> [!tip]x\n> y", "> [!]\n> y", "> [! ]\n> y", "> [!\u00a0]\n> y", "> [!\t]\n> y", "> [!tip]{.red}x\n> y", "> [!tip]{.red\n> y"]) {
      expect(render(src)).not.toContain("callout");
    }
  });
  it("a body after the marker line stays when attributes follow the name", () => {
    expect(render("> [!tip]{.blue} Titulek\n> tělo")).toMatch(/Titulek[\s\S]*<p[^>]*>tělo<\/p>/);
  });
  it("every icon of the list in MarkdownKit has its shapes in the bundle and the other way round", () => {
    const swift = fs.readFileSync(path.join(root, "Packages/MarkdownKit/Sources/MarkdownKit/CalloutVocabulary.swift"), "utf8");
    const listed = [...swift.split("// BEGIN ICONS")[1].split("// END ICONS")[0].matchAll(/"([a-z0-9-]+)"/g)].map((m) => m[1]);
    expect(Object.keys(CALLOUT_ICONS).sort()).toEqual([...listed].sort());
  });
  it("the palette and the defaults are those of MarkdownKit", () => {
    const swift = fs.readFileSync(path.join(root, "Packages/MarkdownKit/Sources/MarkdownKit/CalloutVocabulary.swift"), "utf8");
    const colors = /colors: \[String\] = \[([^\]]*)\]/.exec(swift)[1].match(/"(\w+)"/g).map((c) => c.slice(1, -1));
    expect(colors).toEqual(CALLOUT_COLORS);
    const defaults = Object.fromEntries([...swift.matchAll(/"(\w+)": \("(\w+)", "([\w-]+)"\)/g)].map((m) => [m[1], [m[2], m[3]]]));
    expect(defaults).toEqual(CALLOUT_DEFAULTS);
    for (const [c, i] of Object.values(CALLOUT_DEFAULTS)) {
      expect(CALLOUT_COLORS).toContain(c);
      expect(CALLOUT_ICONS).toHaveProperty(i);
    }
  });
});
