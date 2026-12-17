// @vitest-environment jsdom
import { describe, expect, it } from "vitest";
import { installEditClick } from "../src/edit-click.js";
import { sourcePosition } from "../src/selection.js";
import { sourcePositionProblems } from "../scripts/visible-corpus.mjs";
import { render } from "./helpers.js";

// Where the text of the page is in the source, as the parser puts it on the page (`plugins/srcpos.js`).

function page(text, env = {}) {
  document.body.innerHTML = `<main id="content">${render(text, { lineMarks: true, links: { Page: "Page.md" }, ...env })}</main>`;
  return document.getElementById("content");
}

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
    expect(sourcePosition(cells[0].firstChild.firstChild, 1)).toEqual({ line: 2, column: 3 });
    expect(sourcePosition(cells[1].firstChild.firstChild, 0)).toEqual({ line: 2, column: 9 });
    expect(at(page("## Head ##\n"), "Head")).toEqual({ line: 0, column: 3 });
  });

  it("keeps an escape and an entity whole: a point in it is its start or its end", () => {
    const root = page("a \\* b &amp; c\n");
    const star = [...root.querySelectorAll("[data-sl]")];
    expect(star.map((e) => e.getAttribute("data-sl"))).toEqual(["2", "5"]);
    expect(sourcePosition(star[0].firstChild, 0)).toEqual({ line: 0, column: 2 });
    expect(sourcePosition(star[0].firstChild, 1)).toEqual({ line: 0, column: 4 });
    expect(sourcePosition(star[1].firstChild, 1)).toEqual({ line: 0, column: 12 });
    expect(at(root, " c")).toEqual({ line: 0, column: 12 });
  });

  it("is where the text is after what is not shown: a comment, formatting, a code span", () => {
    expect(at(page("%% c %% shown\n"), "shown")).toEqual({ line: 0, column: 8 });
    expect(at(page("a **bold** and `code` end\n"), "bold")).toEqual({ line: 0, column: 4 });
    expect(at(page("a **bold** and `code` end\n"), " end")).toEqual({ line: 0, column: 21 });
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

  it("is right after a line the page moves, and when a block is told apart from the lines before it", () => {
    const root = page("para\n\n- item one\n- item two\n");
    const second = root.querySelectorAll("li")[1];
    expect(sourcePosition(second.firstChild.firstChild, 0)).toEqual({ line: 3, column: 2 });
    // the line is relative to the block: the page shifts the `data-line` of a block and the position follows
    second.setAttribute("data-line", "13");
    expect(sourcePosition(second.firstChild.firstChild, 0)).toEqual({ line: 13, column: 2 });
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
    const uninstall = installEditClick(document, { post: (m) => posted.push(m) });
    node.parentElement.dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true, altKey: true }));
    uninstall();
    delete document.caretRangeFromPoint;
    expect(posted).toHaveLength(1);
    expect(posted[0]).toMatchObject({ type: "editAt", line: 0, word: "two", sourceLine: 0, sourceColumn: 7 });
  });
});
