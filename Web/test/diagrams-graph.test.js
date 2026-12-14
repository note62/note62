// @vitest-environment jsdom
import { beforeEach, describe, expect, it, vi } from "vitest";

const dotCalls = [];
vi.mock("../src/graphviz-loader.js", () => ({
  async renderDot(src, colors) {
    dotCalls.push({ src, colors });
    if (src.includes("BROKEN")) throw new Error("syntax error in line 1");
    if (src.includes("FILLED")) {
      const t = colors.text;
      return (
        `<svg xmlns="http://www.w3.org/2000/svg"><g class="graph" transform="translate(4 40)"><g class="node">` +
        `<polygon fill="navy" stroke="${t}" points="0,0 80,0 80,30 0,30"/><text x="5" y="20" font-size="14" fill="${t}">filled</text></g>` +
        `<g class="node"><polygon fill="none" stroke="${t}" points="100,0 180,0 180,30 100,30"/><text x="105" y="20" font-size="14" fill="${t}">open</text></g></g></svg>`
      );
    }
    return `<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script><text onload="x()">${src.length}</text></svg>`;
  },
}));
vi.mock("../src/markmap-loader.js", () => ({
  async renderMarkmap(src) {
    if (src.trim() === "") throw Object.assign(new Error("Empty mind map"), { code: "empty" });
    return (
      `<svg xmlns="http://www.w3.org/2000/svg" class="markmap"><style>.m{fill:red}</style><g>` +
      `<foreignObject width="40" height="20"><div xmlns="http://www.w3.org/1999/xhtml"><b>${src.length}</b>` +
      `<img src="https://example.com/x.png" onerror="x()"><script>alert(1)</script></div></foreignObject></g></svg>`
    );
  },
}));

const { hydrateDiagrams, setTheme, whenIdle } = await import("../src/diagrams.js");
const { renderMarkdown } = await import("../src/render.js");
const { outlineToTree } = await import("../src/markmap-outline.js");

function placeholder(kind, hash, src) {
  const el = document.createElement("div");
  el.className = "diagram";
  el.dataset.kind = kind;
  el.dataset.hash = hash;
  el.innerHTML = `<div class="diagram-body"><pre class="diagram-pending"><code></code></pre></div>`;
  el.querySelector("code").textContent = src;
  return el;
}

describe("Graphviz and Markmap blocks", () => {
  beforeEach(() => {
    dotCalls.length = 0;
    document.body.innerHTML = "";
    setTheme("light", {});
  });

  it("dot, graphviz and markmap fences become diagram placeholders of the right kind", () => {
    const html = renderMarkdown("```dot\ndigraph { a -> b }\n```\n\n```Graphviz\ngraph { a }\n```\n\n```markmap\n# Map\n```\n\n```constructor\nx\n```\n", {
      notePath: "N.md",
    });
    expect(html.match(/data-kind="graphviz"/g)).toHaveLength(2);
    expect(html.match(/data-kind="markmap"/g)).toHaveLength(1);
    expect(html).toContain("language-constructor");
    expect(html).not.toMatch(/data-kind="constructor"/);
  });

  it("renders DOT, passes the theme text colour and sanitises the SVG", async () => {
    const root = document.createElement("div");
    const el = placeholder("graphviz", "g1-2", "digraph { a -> b }");
    root.append(el);
    document.body.append(root);
    await hydrateDiagrams(root);
    await whenIdle();
    expect(el.querySelector("svg text")).not.toBeNull();
    expect(el.innerHTML).not.toContain("<script");
    expect(el.innerHTML).not.toContain("onload");
    expect(dotCalls[0].colors.text).toMatch(/^#/);
  });

  it("text on a filled node follows the theme palette (text / background variables), open nodes keep the text colour", async () => {
    const root = document.documentElement.style;
    root.setProperty("--n62-text", "#222222");
    root.setProperty("--n62-background", "#fafafa");
    setTheme("light", {});
    const host = document.createElement("div");
    const el = placeholder("graphviz", "f1-2", "FILLED");
    host.append(el);
    document.body.append(host);
    await hydrateDiagrams(host);
    await whenIdle();
    const fill = (name) => [...el.querySelectorAll("text")].find((t) => t.textContent === name).getAttribute("fill");
    expect(fill("filled")).toBe("#fafafa");
    expect(fill("open")).toBe("#222222");
    root.removeProperty("--n62-text");
    root.removeProperty("--n62-background");
  });

  it("an invalid DOT source becomes an error block, the next diagram still renders", async () => {
    const root = document.createElement("div");
    const bad = placeholder("graphviz", "b1-2", "BROKEN");
    const ok = placeholder("graphviz", "c1-2", "digraph { a }");
    root.append(bad, ok);
    document.body.append(root);
    await hydrateDiagrams(root);
    await whenIdle();
    expect(bad.querySelector(".diagram-error")?.textContent).toContain("syntax error in line 1");
    expect(ok.querySelector("svg")).not.toBeNull();
  });

  it("Markmap output keeps node text (foreignObject) but loses scripts, images and handlers", async () => {
    const root = document.createElement("div");
    const el = placeholder("markmap", "m1-2", "# Map\n- a");
    root.append(el);
    document.body.append(root);
    await hydrateDiagrams(root);
    await whenIdle();
    expect(el.querySelector("svg.markmap foreignObject b")).not.toBeNull();
    expect(el.innerHTML).not.toContain("<script");
    expect(el.innerHTML).not.toContain("<img");
    expect(el.innerHTML).not.toContain("onerror");
  });
});

describe("job context", () => {
  it("Graphviz colours follow the theme the job was scheduled in, not the one at render time", async () => {
    document.documentElement.style.setProperty("--n62-text", "#111111");
    setTheme("light", {});
    const root = document.createElement("div");
    const el = placeholder("graphviz", "t1-2", "digraph { a }");
    root.append(el);
    document.body.append(root);
    const first = hydrateDiagrams(root);
    document.documentElement.style.setProperty("--n62-text", "#eeeeee"); // the appearance flips while queued
    setTheme("dark", {});
    await first;
    await whenIdle();
    expect(dotCalls[0].colors.text).toBe("#111111");
    document.documentElement.style.removeProperty("--n62-text");
  });

  it("a markmap placeholder carries its note, and the hash depends on it", () => {
    const src = "```markmap\n# A\n- [x](B.md)\n```\n";
    const a = renderMarkdown(src, { notePath: "a/N.md" });
    const b = renderMarkdown(src, { notePath: "b/N.md" });
    expect(a).toContain('data-note="a/N.md"');
    expect(a.match(/data-hash="([^"]+)"/)[1]).not.toBe(b.match(/data-hash="([^"]+)"/)[1]);
    const m = renderMarkdown("```mermaid\nA\n```\n", { notePath: "a/N.md" });
    expect(m).not.toContain("data-note");
  });
});

describe("empty mind map", () => {
  it("is an error block with the localised message", async () => {
    setTheme("light", { markmapEmpty: "Prázdná mapa" });
    const root = document.createElement("div");
    const el = placeholder("markmap", "e1-2", "  ");
    root.append(el);
    document.body.append(root);
    await hydrateDiagrams(root);
    await whenIdle();
    expect(el.querySelector(".diagram-error")?.textContent).toContain("Prázdná mapa");
  });
});

describe("outline to mind map tree", () => {
  const shape = (n) => ({ t: n.content.replace(/<[^>]+>/g, ""), c: n.children.map(shape) });

  it("headings and nested lists become nested nodes", () => {
    const tree = outlineToTree("# Root\n\n## A\n\n- a1\n  - a11\n- a2\n\n## B\n\ntext\n");
    expect(shape(tree)).toEqual({
      t: "Root",
      c: [
        { t: "A", c: [{ t: "a1", c: [{ t: "a11", c: [] }] }, { t: "a2", c: [] }] },
        { t: "B", c: [{ t: "text", c: [] }] },
      ],
    });
  });

  it("several top-level headings get an empty root; inline markup is kept, raw HTML is text", () => {
    const tree = outlineToTree("# One\n# Two **bold** <b>x</b>\n");
    expect(tree.content).toBe("");
    expect(tree.children).toHaveLength(2);
    expect(tree.children[1].content).toContain("<strong>bold</strong>");
    expect(tree.children[1].content).toContain("&lt;b&gt;");
  });

  it("a nested list of another kind, or text after it, stays under its parent item", () => {
    const tree = outlineToTree("- Parent\n  - Child\n\n  1. Other child\n\n  more text\n- Sibling\n");
    expect(shape(tree)).toEqual({
      t: "",
      c: [
        { t: "Parent", c: [{ t: "Child", c: [] }, { t: "Other child", c: [] }, { t: "more text", c: [] }] },
        { t: "Sibling", c: [] },
      ],
    });
  });

  it("a heading inside a list item belongs to the item and does not break the list", () => {
    const tree = outlineToTree("- # Heading\n- Sibling\n");
    expect(shape(tree)).toEqual({ t: "", c: [{ t: "Heading", c: [] }, { t: "Sibling", c: [] }] });
  });

  it("links carry the page's link metadata (external marker, note path)", () => {
    const tree = outlineToTree("# R\n- [Web](https://example.com)\n- [Note](../Other.md)\n", "a/b/N.md");
    const [web, note] = tree.children.map((c) => c.content);
    expect(web).toContain('data-external="1"');
    expect(note).toContain('data-path="a/Other.md"');
    expect(note).toContain("md-link");
  });

  it("an empty outline has no nodes", () => {
    const tree = outlineToTree("   \n");
    expect(tree.content).toBe("");
    expect(tree.children).toEqual([]);
  });
});
