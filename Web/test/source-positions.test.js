// @vitest-environment jsdom
import { describe, expect, it } from "vitest";
import { installEditClick } from "../src/edit-click.js";
import { sourcePosition as positionIn } from "../src/selection.js";
import { sourcePositionProblems } from "../scripts/visible-corpus.mjs";
import DOMPurify from "dompurify";
import { sanitize } from "../src/sanitize.js";
import { render } from "./helpers.js";

// Where the text of the page is in the source, as the parser puts it (`plugins/srcpos.js`): the page has no positions, the note
// rendered again with them (the twin) has.

let twin = null;

function page(text, env = {}) {
  const options = { lineMarks: true, links: { Page: "Page.md" }, ...env };
  document.body.innerHTML = `<main id="content">${render(text, options)}</main>`;
  const template = document.createElement("template");
  template.innerHTML = render(text, { ...options, srcPos: true });
  twin = template.content;
  return document.getElementById("content");
}

const sourcePosition = (node, offset) => positionIn(node, offset, twin);

/** The text node that holds `needle`. */
function textNode(root, needle) {
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  for (let n = walker.nextNode(); n; n = walker.nextNode()) if (n.data.includes(needle)) return n;
  throw new Error(`no text ${needle}`);
}

/** The position of the character `at` of the text that holds `needle`. */
function at(root, needle, offset = 0) {
  const node = textNode(root, needle);
  return sourcePosition(node, node.data.indexOf(needle) + offset);
}

describe("the position of the text in the source", () => {
  it("is the line and the column of a plain paragraph, and counts a line of its own in a paragraph of several", () => {
    const root = page("one two\nthree four\n");
    expect(at(root, "two")).toEqual({ line: 0, column: 4 });
    expect(at(root, "four", 2)).toEqual({ line: 1, column: 8 });
  });

  it("counts the prefix of a container: a list, a nested list, a quote, a callout", () => {
    expect(at(page("- a\n  - nested text\n"), "nested")).toEqual({ line: 1, column: 4 });
    expect(at(page("1. one\n   second\n"), "second")).toEqual({ line: 1, column: 3 });
    expect(at(page("> > deep text\n"), "deep")).toEqual({ line: 0, column: 4 });
    const callout = page("> [!note] The title\n> body here\n");
    expect(at(callout, "title")).toEqual({ line: 0, column: 14 });
    expect(at(callout, "here")).toEqual({ line: 1, column: 7 });
  });

  it("takes the cell of a table and the text of a heading from where they are in their line", () => {
    const table = page("| a | same |\n| --- | --- |\n| same | b |\n");
    expect(at(table, "same")).toEqual({ line: 0, column: 6 });
    const cells = [...table.querySelectorAll("tbody td")];
    expect(sourcePosition(cells[0].firstChild, 1)).toEqual({ line: 2, column: 3 });
    expect(sourcePosition(cells[1].firstChild, 0)).toEqual({ line: 2, column: 9 });
    expect(at(page("## Head ##\n"), "Head")).toEqual({ line: 0, column: 3 });
    // without the outer pipes a cell that ends the line is still not the first one
    const bare = page("same | same\n--- | ---\nsame | same\n");
    const cols = [...bare.querySelectorAll("tbody td")].map((td) => sourcePosition(td.firstChild, 0));
    expect(cols).toEqual([{ line: 2, column: 0 }, { line: 2, column: 7 }]);
  });

  it("keeps an escape and an entity whole: a point in it is its start or its end", () => {
    const root = page("a \\* b &amp; c\n");
    const text = root.querySelector("p").firstChild;
    expect(text.data).toBe("a * b & c\n".trimEnd());
    expect(root.querySelector("[data-sm]")).toBeNull(); // the page itself has no positions
    expect(twin.querySelector("p").getAttribute("data-sm")).toContain("/2");
    expect(sourcePosition(text, 2)).toEqual({ line: 0, column: 2 });
    expect(sourcePosition(text, 3)).toEqual({ line: 0, column: 4 });
    expect(sourcePosition(text, 6)).toEqual({ line: 0, column: 7 });
    expect(sourcePosition(text, 7)).toEqual({ line: 0, column: 12 });
    expect(sourcePosition(text, 8)).toEqual({ line: 0, column: 13 });
  });

  it("is where the text is after what is not shown: a comment, formatting, a code span", () => {
    expect(at(page("%% c %% shown\n"), "shown")).toEqual({ line: 0, column: 8 });
    expect(at(page("a **bold** and `code` end\n"), "bold")).toEqual({ line: 0, column: 4 });
    expect(at(page("a **bold** and `code` end\n"), " end")).toEqual({ line: 0, column: 21 });
    // raw HTML is an element the tokens do not tell of: its text has no position, the text around it keeps its own
    const raw = page('x <span title="> a">in</span> y *z*\n');
    expect(at(raw, " y ")).toEqual({ line: 0, column: 29 });
    expect(at(raw, "z")).toEqual({ line: 0, column: 33 });
    expect(at(raw, "in")).toBeNull();
    // a tag the sanitiser takes away leaves its text in the parent: the parent gives its map up
    const unknown = page("a <foo>hidden</foo> tail\n");
    expect(unknown.querySelector("p").textContent).toContain("a hidden tail");
    expect(at(unknown, "hidden")).toBeNull();
    expect(at(unknown, "tail")).toBeNull();
  });

  it("is where the text is across the parts a task is split into, and puts a chip at the start of its token", () => {
    const root = page("- [ ] every **day** day #tag ^id\n  next @2026-12-11 line\n");
    expect(at(root, "every")).toEqual({ line: 0, column: 6 });
    expect(at(root, "day", 0)).toEqual({ line: 0, column: 14 });
    expect(at(root, "next")).toEqual({ line: 1, column: 2 });
    const chip = root.querySelector(".chip-date");
    expect(sourcePosition(chip.firstChild, 3)).toEqual({ line: 1, column: 7 });
    expect(sourcePosition(root.querySelector(".tag").firstChild, 2)).toEqual({ line: 0, column: 24 });
  });

  it("goes across a bare address, a wikilink and a text that a bracketed span splits", () => {
    const root = page("see https://example.org/x and [[Page]] [badge]{.badge} end\n");
    expect(at(root, " and")).toEqual({ line: 0, column: 25 });
    expect(sourcePosition(root.querySelector(".wikilink").firstChild, 2)).toEqual({ line: 0, column: 30 });
    expect(at(root, "badge")).toEqual({ line: 0, column: 40 });
    expect(at(root, " end")).toEqual({ line: 0, column: 54 });
  });

  it("finds the element of the page in the twin by its place under the block, among the blocks of the same line", () => {
    const root = page("para\n\n- item one\n- item two\n- - a\n  - b\n");
    const second = root.querySelectorAll("li")[1];
    expect(sourcePosition(second.firstChild, 0)).toEqual({ line: 3, column: 2 });
    // two items of one line: the second of them is told from the first by its order
    const inner = root.querySelectorAll("li")[3];
    expect(sourcePosition(textNode(inner, "a"), 0)).toEqual({ line: 4, column: 4 });
    expect(sourcePosition(textNode(root.querySelectorAll("li")[4], "b"), 0)).toEqual({ line: 5, column: 4 });
  });

  it("keeps the maps through the sanitiser the page uses for the twin", () => {
    const html = render("one **two** \\* x\n", { lineMarks: true, srcPos: true });
    const clean = sanitize(DOMPurify, html, { RETURN_DOM_FRAGMENT: true });
    expect(clean.querySelector("p").getAttribute("data-sm")).toContain("/2");
    expect(clean.querySelector("strong").getAttribute("data-sm")).toMatch(/^0:6\+3$/);
  });

  it("has no position where the twin is not the page (the note changed, an element the page made)", () => {
    const root = page("one two\n");
    const p = root.querySelector("p");
    p.append(document.createElement("em")); // an element the twin has not
    p.lastChild.textContent = "x";
    expect(sourcePosition(p.lastChild.firstChild, 0)).toBeNull();
    expect(at(root, "two", 1)).toEqual({ line: 0, column: 5 });
    twin = document.createDocumentFragment();
    expect(at(root, "two", 1)).toBeNull();
  });

  it("has no position when the page has none", () => {
    expect(sourcePosition(null, 0)).toBeNull();
    const none = page("plain\n", { lineMarks: false });
    expect(sourcePosition(textNode(none, "plain"), 1)).toBeNull();
  });
});

describe("the invariant of the positions", () => {
  it("holds for the cases that made the words of a line differ", () => {
    for (const doc of [
      "- [ ] every **day** day\n",
      "- [ ] first\n  every day day\n",
      'before <span title="> hello">hello</span> hello\n',
      "> - [x] a \\*b\\* c &lt; d\n> - e [[Page|alias]] f\n",
      "[a [nested] link](x.md) and ![[Page]] text^[note (with (parens))] after\n",
      "| a \\| b | c |\n| --- | --- |\n| `x` | &copy; y |\n",
    ]) {
      const { problems, checked } = sourcePositionProblems(doc, (text, env) => render(text, env), document);
      expect(problems, doc).toEqual([]);
      expect(checked, doc).toBeGreaterThan(0);
    }
  });
});

describe("⌥-click", () => {
  it("sends the position in the source with the click, where the page has one", () => {
    const root = page("one **two** three\n");
    const node = textNode(root, "two");
    document.caretRangeFromPoint = () => ({ startContainer: node, startOffset: 1 });
    const posted = [];
    const uninstall = installEditClick(document, { post: (m) => posted.push(m), twin: () => twin });
    node.parentElement.dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true, altKey: true }));
    uninstall();
    delete document.caretRangeFromPoint;
    expect(posted).toHaveLength(1);
    expect(posted[0]).toMatchObject({ type: "editAt", line: 0, word: "two", sourceLine: 0, sourceColumn: 7 });
  });
});
