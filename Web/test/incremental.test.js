// @vitest-environment jsdom
// The DOM after incremental updates must be the DOM of a full render (docs/04, issue #10).
import fs from "node:fs";
import DOMPurify from "dompurify";
import morphdom from "morphdom";
import { describe, expect, it } from "vitest";
import { canonicalChildren } from "../src/canon.js";
import { PreviewDocument } from "../src/preview-doc.js";
import { renderMarkdown } from "../src/render.js";
import { sanitize } from "../src/sanitize.js";
import { envFor } from "../scripts/vault-index.mjs";
import { index, readNote } from "./helpers.js";

const morphOptions = {
  onBeforeElUpdated(from, to) {
    if (from.isEqualNode(to)) return false;
    return true;
  },
};
const deps = { sanitize: (html) => sanitize(DOMPurify, html, { RETURN_DOM_FRAGMENT: true }), morphdom, morphOptions };

function makeDoc() {
  const root = document.createElement("div");
  document.body.append(root);
  return new PreviewDocument(root, deps);
}

const shown = (doc) => canonicalChildren(doc.root);

/** What the preview showed before block-wise rendering: the whole HTML sanitised in one piece. */
function legacy(text, env) {
  const fragment = sanitize(DOMPurify, renderMarkdown(text, env), { RETURN_DOM_FRAGMENT: true });
  return canonicalChildren(fragment);
}

// small deterministic generator (mulberry32)
function rng(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

// fragments that change the block structure of a note
const FRAGMENTS = [
  "\n", "\n\n", "\n\n\n", " ", "a", "ž", "x y", "# ", "## ", "###", "- ", "- [ ] ", "- [x] ", "1. ", "> ", "> [!tip] ", "```", "```mermaid\nA-->B\n```", "~~~",
  "|", "| a | b |\n|---|---|\n", "[[", "]]", "[[Uvod]]", "![[Transkluze B]]", "![[Embed]]", "%%", "$$", "$x^2$", "<div>", "</div>", "<kbd>k</kbd>", "<b>",
  "</b>", "<!--", "-->", "[^1]", "[^1]: pozn.\n", "[ref]: http://example.com\n", "[ref]", "    ", "\t", "---\n", "===\n", "***", "**", "*", "`", "\\", "${toc}\n",
  "^blk", "#tag", "@2026-12-11", "!!", "==", "[a](#b)", "![i](x.png)", "<p data-line=\"3\">x</p>", "<table>", "\r\n",
];

function randomEdit(text, r) {
  const at = Math.floor(r() * (text.length + 1));
  const pick = r();
  if (pick < 0.45) return text.slice(0, at) + FRAGMENTS[Math.floor(r() * FRAGMENTS.length)] + text.slice(at);
  if (pick < 0.7) {
    const len = 1 + Math.floor(r() * 30);
    return text.slice(0, at) + text.slice(at + len);
  }
  if (pick < 0.85) {
    // typing: a few characters in a row
    const word = "tex".slice(0, 1 + Math.floor(r() * 3));
    return text.slice(0, at) + word + text.slice(at);
  }
  if (pick < 0.93) {
    // duplicate a line
    const lines = text.split("\n");
    const i = Math.floor(r() * lines.length);
    lines.splice(i, 0, lines[i]);
    return lines.join("\n");
  }
  // move a few lines
  const lines = text.split("\n");
  const i = Math.floor(r() * lines.length);
  const chunk = lines.splice(i, 1 + Math.floor(r() * 4));
  lines.splice(Math.floor(r() * (lines.length + 1)), 0, ...chunk);
  return lines.join("\n");
}

const ROUNDS = Number(process.env.PREVIEW_FUZZ_ROUNDS || 1);
const NOTES = [
  "Uvod.md", "README.md", "format/Callouty.md", "format/Tabulky.md", "format/Dalsi prvky.md", "format/Embedy.md", "format/Odkazy.md", "format/Frontmatter.md",
  "format/CRLF.md", "format/BOM.md", "format/Badge.md", "format/Transkluze A.md", "tasks/Okrajove pripady.md", "tasks/Podukoly.md", "tasks/Opakovani.md",
  "Projects/Kolo/Plan.md", "Areas/Sport.md",
];

describe("incremental update = full render", () => {
  it("random edits of sample notes give the same DOM as a full render", () => {
    let steps = 0;
    const modes = { incremental: 0, full: 0, whole: 0, none: 0 };
    for (let round = 0; round < ROUNDS; round++) for (const [n, rel] of NOTES.entries()) {
      const r = rng(1000 + n + 7919 * round);
      const env = envFor(index, rel, readNote(rel));
      let text = readNote(rel);
      const history = [text];
      const doc = makeDoc();
      doc.update(text, env, { envChanged: true });
      for (let step = 0; step < 60; step++) {
        const prev = text;
        const edits = 1 + (r() < 0.2 ? Math.floor(r() * 3) : 0);
        for (let e = 0; e < edits; e++) text = randomEdit(text, r);
        history.push(text);
        let res;
        try {
          res = doc.update(text, env);
        } catch (error) {
          if (process.env.PREVIEW_FUZZ_DUMP) fs.writeFileSync(process.env.PREVIEW_FUZZ_DUMP, JSON.stringify({ prev, text, rel, history }));
          throw error;
        }
        modes[res.mode]++;
        steps++;
        if (doc.blocks) {
          // the bookkeeping behind the fast path: line table and block ranges of the current text
          const want = [0];
          for (let k = doc.body.indexOf("\n"); k >= 0; k = doc.body.indexOf("\n", k + 1)) want.push(k + 1);
          expect(doc.lineStarts).toEqual(want);
          const lineCount = want.length;
          let prevEnd = 0;
          for (const b of doc.blocks) {
            expect(b.start).toBeGreaterThanOrEqual(prevEnd);
            expect(b.end).toBeGreaterThan(b.start);
            expect(b.end).toBeLessThanOrEqual(lineCount + 1);
            prevEnd = b.end;
          }
        }
        const expected = legacy(text, env);
        if (shown(doc) !== expected) {
          if (process.env.PREVIEW_FUZZ_DUMP) fs.writeFileSync(process.env.PREVIEW_FUZZ_DUMP, JSON.stringify({ prev, text, rel, history }));
          // report the first difference compactly
          const a = shown(doc);
          let i = 0;
          while (i < a.length && a[i] === expected[i]) i++;
          throw new Error(`${rel} step ${step} (${res.mode}): DOM differs at ${i}\n  incremental: …${a.slice(Math.max(0, i - 80), i + 120)}\n  full:        …${expected.slice(Math.max(0, i - 80), i + 120)}\n  text: ${JSON.stringify(text.slice(0, 400))}`);
        }
      }
    }
    expect(steps).toBeGreaterThan(900);
    expect(modes.incremental).toBeGreaterThan(modes.full / 4); // the fast path is really taken
  }, 120_000);

  // Each step also renders the whole note the old way as the reference (~40 ms for this note, several times that on a
  // slow CI runner), while the incremental update itself takes ~6 ms. 80 steps in one test came close to vitest's 5 s
  // limit, so they are split into independent runs with their own seed and the limit is set explicitly.
  it.each([7, 8, 9, 10])("typing characters into prose is incremental and equal to a full render (seed %i)", (seed) => {
    const paragraphs = Array.from({ length: 200 }, (_, i) => `Odstavec ${i} s **tučným** textem a [[Uvod]].\n`);
    const withHeadings = paragraphs.map((p, i) => (i % 20 === 0 ? `## Kapitola ${i / 20}\n\n${p}` : p)).join("\n");
    const env = envFor(index, "Uvod.md", "[[Uvod]]");
    const doc = makeDoc();
    let text = withHeadings;
    doc.update(text, env, { envChanged: true });
    const r = rng(seed);
    let incremental = 0;
    for (let i = 0; i < 20; i++) {
      // a position inside a paragraph, not in a heading line
      let at;
      do at = Math.floor(r() * text.length);
      while (/^#/.test(text.slice(text.lastIndexOf("\n", at) + 1, text.lastIndexOf("\n", at) + 3)) || text[at] === "\n");
      text = text.slice(0, at) + "x" + text.slice(at);
      const res = doc.update(text, env);
      if (res.mode === "incremental") {
        incremental++;
        expect(res.window.chars).toBeLessThan(900); // a few blocks, never the whole note
      }
      expect(shown(doc)).toBe(legacy(text, env));
    }
    expect(incremental).toBe(20);
  }, 30_000);

  it("a global change only re-renders the blocks whose markup differs", () => {
    const env = { notePath: "N.md" };
    const doc = makeDoc();
    let text = Array.from({ length: 60 }, (_, i) => `## Kapitola ${i}\n\nOdstavec ${i}.\n`).join("\n");
    doc.update(text, env, { envChanged: true });
    const untouched = doc.root.querySelector("#kapitola-40");
    text = text.replace("## Kapitola 3\n", "## Kapitola tři\n"); // a heading edit is a full render, but nearly every block is reused
    const res = doc.update(text, env);
    expect(res.mode).toBe("full");
    expect(res.reused).toBeGreaterThan(100);
    expect(shown(doc)).toBe(legacy(text, env));
    expect(doc.root.querySelector("#kapitola-40")).toBe(untouched);
    // after lines were added the stored markup is outdated: the next global change still gives the right page
    text = text.replace("Odstavec 5.\n", "Odstavec 5.\n\nnový\n").replace("## Kapitola 9\n", "## Kapitola 9!\n");
    doc.update(text, env);
    expect(shown(doc)).toBe(legacy(text, env));
    text = text.replace("## Kapitola 20\n", "## Kapitola 20!\n");
    doc.update(text, env);
    expect(shown(doc)).toBe(legacy(text, env));
  });

  it("a width(n) edit in the table comment re-renders the table (docs/22)", () => {
    const env = { notePath: "N.md" };
    const doc = makeDoc();
    const filler = Array.from({ length: 30 }, (_, i) => `odstavec ${i}\n`).join("\n");
    const note = (w, cell) => `${filler}\n<!-- table\nwidth(${w})\nwidth(1)\n-->\n| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | ${cell} |\n\n${filler}`;
    doc.update(note(1, "x"), env, { envChanged: true });
    for (const text of [note(3, "x"), note(5, "x"), note(5, "y"), note(2, "z")]) {
      doc.update(text, env);
      // the sanitiser drops whitespace right after a leading comment: only blank text between blocks may differ
      const tight = (html) => html.replace(/>\s+</g, "><");
      expect(tight(shown(doc))).toBe(tight(legacy(text, env)));
    }
    expect(doc.root.querySelector("col").getAttribute("style")).toContain("66.7%");
  });

  it("adding and removing lines shifts data-line of the blocks below", () => {
    const env = { notePath: "N.md" };
    const doc = makeDoc();
    let text = Array.from({ length: 40 }, (_, i) => `- [ ] úkol ${i}\n`).join("\n") + "\n# konec\n";
    doc.update(text, env, { envChanged: true });
    for (const edit of ["\n\nnový odstavec\n", "", "\n\n\n"]) {
      text = text.replace("- [ ] úkol 3\n", "- [ ] úkol 3\n" + edit);
      const res = doc.update(text, env);
      expect(["incremental", "full", "none"]).toContain(res.mode);
      expect(shown(doc)).toBe(legacy(text, env));
    }
    const li = doc.root.querySelectorAll("li.task");
    expect(li[li.length - 1].dataset.line).toBe(String(text.split("\n").findIndex((l) => l.includes("úkol 39"))));
  });

  it("falls back for global changes: headings, footnotes, references, transclusion counts", () => {
    const note = "Úvod[^1]\n\n[^1]: pozn.\n\n## A\n\ntext\n\n## A\n\n[x]: http://x.cz\n\n[x] odkaz\n\n![[B]]\n\n![[B]]\n";
    const env = { notePath: "N.md", links: { B: "b.md" }, notes: { "b.md": "## Sekce\n\nobsah\n" } };
    const doc = makeDoc();
    doc.update(note, env, { envChanged: true });
    expect(shown(doc)).toBe(legacy(note, env));
    const edits = [
      (t) => t.replace("text", "text změna"),
      (t) => t.replace("## A\n\ntext", "## AA\n\ntext"), // heading id and duplicate numbering
      (t) => t.replace("pozn.", "jiná pozn."),
      (t) => t.replace("[x]: http://x.cz", "[x]: http://y.cz"),
      (t) => t.replace("[x] odkaz", "[x] odkaz!"),
      (t) => t.replace("![[B]]\n\n![[B]]", "![[B]]"),
      (t) => t + "\n![[B]]\n",
      (t) => "![[B]]\n\n" + t,
    ];
    let text = note;
    for (const edit of edits) {
      text = edit(text);
      doc.update(text, env);
      expect(shown(doc)).toBe(legacy(text, env));
    }
  });

  it("a reference definition inside a blockquote or a list is a global change too", () => {
    const env = { notePath: "N.md" };
    for (const container of ["> ", "- ", "1. ", "> - "]) {
      const note = `${container}[x]: http://x.cz\n\nodstavec\n\nčtvrtý\n\n[x] odkaz\n`;
      const doc = makeDoc();
      doc.update(note, env, { envChanged: true });
      expect(shown(doc)).toBe(legacy(note, env));
      const edited = note.replace("http://x.cz", "http://y.cz");
      doc.update(edited, env);
      expect(shown(doc)).toBe(legacy(edited, env));
      expect(doc.root.innerHTML).toContain("http://y.cz");
      expect(doc.root.innerHTML).not.toContain("http://x.cz");
    }
  });

  it("raw HTML that is not self-contained renders as one piece, like before", () => {
    const env = { notePath: "N.md" };
    const doc = makeDoc();
    let text = "první\n\n<div>\nuvnitř\n\n**tučné** za mezerou\n\nposlední\n";
    expect(doc.update(text, env, { envChanged: true }).mode).toBe("whole");
    expect(shown(doc)).toBe(legacy(text, env));
    text = text.replace("<div>", "<div>x</div>"); // now balanced: blocks again
    expect(doc.update(text, env).mode).toBe("full");
    expect(shown(doc)).toBe(legacy(text, env));
    text = text.replace("první", "první!");
    expect(doc.update(text, env).mode).toBe("incremental");
    expect(shown(doc)).toBe(legacy(text, env));
  });

  it("a forged data-line attribute stays as written", () => {
    const env = { notePath: "N.md" };
    const doc = makeDoc();
    let text = '<p data-line="99" id="f">x</p>\n\nodstavec\n\nposlední\n';
    doc.update(text, env, { envChanged: true });
    text = "nový řádek\n\n" + text;
    doc.update(text, env);
    expect(shown(doc)).toBe(legacy(text, env));
    expect(doc.root.querySelector("#f").getAttribute("data-line")).toBe("99");
  });

  it("frontmatter changes, CRLF and BOM", () => {
    const env = { notePath: "N.md" };
    const doc = makeDoc();
    let text = "---\ntitle: A\n---\n\nodstavec\n\ndruhý\n";
    doc.update(text, env, { envChanged: true });
    for (const edit of [(t) => t.replace("title: A", "title: B"), (t) => t.replace("---\ntitle: B\n", "---\ntitle: B\ntags: x\n"), (t) => t.replace(/\n/g, "\r\n"), (t) => "﻿" + t, (t) => t.replace(/^﻿?---[\s\S]*?---\r\n/, "")]) {
      text = edit(text);
      doc.update(text, env);
      expect(shown(doc)).toBe(legacy(text, env));
    }
  });

  it("an empty note and a note that becomes empty", () => {
    const env = { notePath: "N.md" };
    const doc = makeDoc();
    for (const text of ["", "x", "", "a\n\nb", "\n\n\n", "a"]) {
      doc.update(text, env);
      expect(shown(doc)).toBe(legacy(text, env));
    }
  });

  it("a changed environment re-renders everything", () => {
    const doc = makeDoc();
    const text = "[[B]] a ![[C]]\n";
    doc.update(text, { notePath: "N.md", links: {} }, { envChanged: true });
    const env2 = { notePath: "N.md", links: { B: "b.md", C: "c.md" }, notes: { "c.md": "vložené" } };
    const res = doc.update(text, env2, { envChanged: true });
    expect(res.mode).toBe("full");
    expect(shown(doc)).toBe(legacy(text, env2));
  });
});
