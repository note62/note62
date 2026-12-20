// @vitest-environment jsdom
import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";
import { textDirection } from "../src/direction.js";
import { render } from "./helpers.js";

// The direction rule against the fixtures the editor is tested with as well
// (Packages/MarkdownKit/Tests/MarkdownKitTests/TextDirectionTests.swift). All the texts are made up.
const fixtures = JSON.parse(fs.readFileSync(path.join(process.cwd(), "test/fixtures/text-direction.json"), "utf8"));

describe("the direction of a paragraph (shared with the editor)", () => {
  for (const { name, text, direction } of fixtures.cases) {
    it(name, () => expect(textDirection(text)).toBe(direction));
  }
});

/** The `dir` of the elements of a rendered note, in document order: `tag:dir`. */
function dirs(markdown) {
  const root = document.createElement("div");
  root.innerHTML = render(markdown);
  return [...root.querySelectorAll("[dir]")].map((e) => `${e.tagName.toLowerCase()}:${e.getAttribute("dir")}`);
}

describe("blocks of the preview get their direction", () => {
  it("a paragraph and a heading right to left", () => {
    expect(dirs("# عنوان الملاحظة\n\nهذه فقرة قصيرة.\n\nA paragraph in English.\n")).toEqual(["h1:rtl", "p:rtl"]);
  });

  it("a heading keeps its anchor", () => {
    expect(render("## כותרת ראשית\n")).toMatch(/<h2 id="[^"]+"[^>]* dir="rtl"|<h2 [^>]*dir="rtl"[^>]*id=/);
  });

  it("a list right to left, with one item left to right", () => {
    // the list and its items follow the words of the whole list; the English item says it differs
    expect(dirs("- البند الأول هنا\n- البند الثاني هنا\n- An English item here\n")).toEqual(["ul:rtl", "li:ltr"]);
  });

  it("a task list right to left", () => {
    expect(dirs("- [ ] مهمة أولى للتجربة\n- [x] مهمة ثانية للتجربة\n")).toEqual(["ul:rtl"]);
  });

  it("a quote and its paragraphs", () => {
    expect(dirs("> ציטוט קצר בעברית\n>\n> עוד שורה של ציטוט\n")).toEqual(["blockquote:rtl"]);
  });

  it("a callout whose title the note does not write goes with its content", () => {
    expect(dirs("> [!note]\n> ملاحظة مهمة جدا هنا\n")).toEqual(["div:rtl"]);
  });

  it("a table right to left, a cell left to right", () => {
    expect(dirs("| الاسم | القيمة |\n| --- | --- |\n| تفاح | Apple |\n")).toEqual(["table:rtl", "td:ltr"]);
  });

  it("code, formulas and addresses are not words of the paragraph", () => {
    expect(dirs("نص `some English code here` نص آخر\n")).toEqual(["p:rtl"]);
    expect(dirs("[رابط](https://example.com/some/english/path/words)\n")).toEqual(["p:rtl"]);
    expect(dirs("معادلة $a + b = c$ بسيطة\n")).toEqual(["p:rtl"]);
  });

  it("a code block in a list right to left has no direction of its own (the style keeps it left to right)", () => {
    const html = render("- البند الأول هنا\n\n  ```js\n  const a = 1;\n  ```\n");
    expect(html).toMatch(/<ul [^>]*dir="rtl"/);
    expect(html).not.toMatch(/<pre[^>]* dir=/);
  });

  it("a wikilink counts with the text it shows (its alias, not a hidden target)", () => {
    expect(dirs("Hello [[שלום עולם]] [[עוד טקסט]]!\n")).toEqual(["p:rtl"]);
    expect(dirs("[[שלום]]\n")).toEqual(["p:rtl"]);
    expect(dirs("שלום [[Some English Note Name|כאן]] עולם\n")).toEqual(["p:rtl"]);
    expect(dirs("Hello [[שלום עולם עוד|world]] again\n")).toEqual([]);
  });

  it("a footnote says its own direction (its wrappers are drawn without attributes)", () => {
    const html = render("Reference[^1]\n\n[^1]: שלום עולם!\n");
    expect(html).toMatch(/<p [^>]*dir="rtl"[^>]*>שלום עולם!/);
    expect(dirs("Reference[^1]\n\n[^1]: Plain footnote.\n")).toEqual([]);
  });

  it("a tag counts with its name", () => {
    expect(dirs("Hello #שלום #עולם\n")).toEqual(["p:rtl"]);
    expect(dirs("שלום #hello #world\n")).toEqual([]);
  });

  it("an item of a tight list goes with its own text, a list inside it with its own", () => {
    // the paragraph of a tight item is not drawn: the item itself must keep the direction of its text
    expect(dirs("- Hello!\n  - שלום עולם עוד טקסט\n")).toEqual(["ul:rtl", "li:ltr", "ul:rtl"]);
    expect(dirs("- שלום!\n  - Hello world and more text\n")).toEqual(["li:rtl", "ul:ltr"]);
  });

  it("a paragraph of numbers follows the block around it", () => {
    expect(dirs("- البند الأول هنا\n- 12 345\n")).toEqual(["ul:rtl"]);
  });
});

describe("Czech and English notes render as before", () => {
  const note = [
    "# Nadpis poznámky",
    "",
    "Příliš žluťoučký kůň úpěl ďábelské ódy. The word كتاب means a book.",
    "",
    "- položka seznamu",
    "- [ ] úkol @2026-12-24",
    "",
    "> citace s textem",
    "",
    "> [!tip] Tip",
    "> obsah tipu",
    "",
    "| Název | Cena |",
    "| --- | ---: |",
    "| Jablko | 12 |",
    "",
    "```python",
    "print('ahoj')",
    "```",
    "",
    "$$a^2 + b^2 = c^2$$",
    "",
  ].join("\n");

  it("no block gets a direction", () => {
    expect(render(note)).not.toContain("dir=");
  });
});

describe("the style has no physical sides where the direction of the text matters", () => {
  const css = fs.readFileSync(path.join(process.cwd(), "src/preview.css"), "utf8");
  // left to right on purpose: diagrams stay left to right, the close button of the zoom is a control of the app,
  // the mark of a task is centred in its box
  const allowed = [/\.diagram/, /\.diagram-zoom-close/, /\.task-circle::after/];

  it("margins, paddings and borders are logical", () => {
    const physical = css
      .split("\n")
      .filter((line) => /(margin|padding|border)-(left|right)\s*:|text-align:\s*(left|right)|float:\s*(left|right)/.test(line))
      .filter((line) => !allowed.some((re) => re.test(line)));
    expect(physical).toEqual([]);
  });
});
