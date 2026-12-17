// @vitest-environment jsdom
import { describe, expect, it } from "vitest";
import { generatedBlock, lineElement, MAX_WORD, selectionLines, sourcePoint } from "../src/selection.js";
import { render } from "./helpers.js";

const NOTE = [
  "# Title", // 0
  "", // 1
  "First line", // 2
  "second line word word", // 3
  "", // 4
  "- a", // 5
  "- b", // 6
  "  - c", // 7
  "", // 8
  "```js", // 9
  "x", // 10
  "y", // 11
  "```", // 12
  "", // 13
  "> q", // 14
  "> r", // 15
  "",
].join("\n");

function page(text = NOTE, env = {}) {
  document.body.innerHTML = `<main id="content">${render(text, { lineMarks: true, ...env })}</main>`;
  return document.getElementById("content");
}

/** The text node of `root` whose text contains `needle`. */
function textOf(root, needle, exact = false) {
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  for (let n = walker.nextNode(); n; n = walker.nextNode()) if (exact ? n.data.trim() === needle : n.data.includes(needle)) return n;
  throw new Error(`no text ${needle}`);
}

/** The first and the last text node inside an element (the runs of text are in spans of their own). */
const firstText = (el) => document.createTreeWalker(el, NodeFilter.SHOW_TEXT).nextNode();
function lastText(el) {
  const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
  let last = null;
  for (let n = walker.nextNode(); n; n = walker.nextNode()) last = n;
  return last;
}

function select(startNode, startOffset, endNode, endOffset) {
  const selection = window.getSelection();
  const range = document.createRange();
  range.setStart(startNode, startOffset);
  range.setEnd(endNode, endOffset);
  selection.removeAllRanges();
  selection.addRange(range);
  return selection;
}

describe("sourcePoint", () => {
  it("gives the line of a block and, in a paragraph of several lines, of the line under the caret", () => {
    const root = page();
    const node = textOf(root, "second line");
    expect(sourcePoint(node, 3).line).toBe(3);
    const first = textOf(root, "First line");
    expect(sourcePoint(first, 2).line).toBe(2);
  });

  it("finds the word under the caret, which of the equal words it is and how far into it the caret is", () => {
    const root = page();
    const node = textOf(root, "second line");
    // `second line word word`: the caret in the middle of the second `word`
    const text = node.data.slice(node.data.indexOf("second"));
    const at = node.data.indexOf("second") + text.lastIndexOf("word") + 2;
    expect(sourcePoint(node, at)).toEqual({ line: 3, word: "word", occurrence: 1, offset: 2 });
    expect(sourcePoint(node, node.data.indexOf("second") + 1)).toEqual({ line: 3, word: "second", occurrence: 0, offset: 1 });
  });

  it("has no word for a caret between words", () => {
    const root = page("a  b\n");
    const node = textOf(root, "a  b");
    const point = sourcePoint(node, 1);
    expect(point.line).toBe(0);
    expect(point.word).toBe("a");
    expect(sourcePoint(node, 2).word).toBeNull();
    const spaced = page("one , two\n");
    const text = textOf(spaced, "one");
    expect(sourcePoint(text, 5).word).toBeNull();
  });

  it("counts a nested list item by its own line, not by the lines of the item around it", () => {
    const root = page();
    expect(sourcePoint(textOf(root, "c", true), 0).line).toBe(7);
    expect(sourcePoint(textOf(root, "b", true), 1).line).toBe(6);
  });

  it("counts the fence line of a code block", () => {
    const root = page();
    const code = textOf(root, "x");
    expect(sourcePoint(code, 0).line).toBe(10);
    expect(sourcePoint(code, code.data.indexOf("y")).line).toBe(11);
  });

  it("does not count a line break twice when the renderer writes `<br>` and a newline", () => {
    const root = page("a\nb\nc\n");
    const node = textOf(root, "c");
    expect(sourcePoint(node, 0).line).toBe(2);
  });

  it("counts the line breaks of a paragraph rendered with strict line breaks", () => {
    const root = page("a\nb\nc\n", { strictLineBreaks: true });
    const node = textOf(root, "c");
    expect(sourcePoint(node, node.data.indexOf("c")).line).toBe(2);
  });

  it("finds the block of a caret between elements", () => {
    const root = page();
    const p = root.querySelector("p");
    expect(sourcePoint(p, 0).line).toBe(2);
    expect(sourcePoint(root, 0)).toBeNull();
  });

  it("takes the block that shows an embedded note for the line of its content", () => {
    document.body.innerHTML =
      '<main id="content"><div class="transclusion" data-line="4"><p data-line="0">inside</p></div></main>';
    const node = textOf(document.getElementById("content"), "inside");
    expect(lineElement(node).dataset.line).toBe("4");
    expect(sourcePoint(node, 1).line).toBe(4);
  });

  it("ignores a data-line that is not a line", () => {
    document.body.innerHTML = '<main id="content"><p data-line="-3">x</p></main>';
    expect(sourcePoint(textOf(document.getElementById("content"), "x"), 0)).toBeNull();
  });
});

describe("selectionLines", () => {
  it("is null without a selection", () => {
    const root = page();
    window.getSelection().removeAllRanges();
    expect(selectionLines(window.getSelection(), root)).toBeNull();
    const node = textOf(root, "First");
    expect(selectionLines(select(node, 2, node, 2), root)).toBeNull();
  });

  it("covers the line of a selected word and the lines of a selection over several blocks", () => {
    const root = page();
    const word = textOf(root, "second line");
    expect(selectionLines(select(word, 0, word, 6), root)).toEqual({ start: 3, end: 3 });
    const first = textOf(root, "First");
    const quote = textOf(root, "q", true);
    expect(selectionLines(select(first, 0, quote, 1), root)).toEqual({ start: 2, end: 14 });
  });

  it("ends a selection that stops at the start of the next block in the block before (a triple click)", () => {
    const root = page();
    const first = textOf(root, "First");
    const item = textOf(root, "a", true);
    expect(selectionLines(select(first, 0, item, 0), root)).toEqual({ start: 2, end: 3 });
  });

  it("covers the whole note for select all", () => {
    const root = page();
    const selection = window.getSelection();
    selection.selectAllChildren(document.body);
    const lines = selectionLines(selection, root);
    expect(lines.start).toBe(0);
    expect(lines.end).toBeGreaterThanOrEqual(14);
  });

  it("is null for a selection outside the note", () => {
    document.body.innerHTML = '<p id="out">outside</p><main id="content"><p data-line="0" data-line-end="1">in</p></main>';
    const out = document.getElementById("out").firstChild;
    expect(selectionLines(select(out, 0, out, 3), document.getElementById("content"))).toBeNull();
  });

  it("covers the whole block for a selection inside the result of a ```tasks block", () => {
    document.body.innerHTML =
      '<main id="content"><p data-line="0" data-line-end="1">before</p>' +
      '<div class="tasks-view" data-line="2" data-line-end="6"><ul><li>one task</li><li>another</li></ul></div></main>';
    const root = document.getElementById("content");
    const one = textOf(root, "one task");
    expect(selectionLines(select(one, 0, one, 3), root)).toEqual({ start: 2, end: 5 });
    // from ordinary text into the block, and the other way round
    const before = textOf(root, "before");
    const another = textOf(root, "another");
    expect(selectionLines(select(before, 1, another, 2), root)).toEqual({ start: 0, end: 5 });
    expect(selectionLines(select(one, 1, another, 2), root)).toEqual({ start: 2, end: 5 });
  });

  it("does the same for a view block, a diagram and an embedded note", () => {
    document.body.innerHTML =
      '<main id="content"><div class="view-block" data-line="1" data-line-end="4"><table><tr><td>cell</td></tr></table></div>' +
      '<div class="diagram" data-line="5" data-line-end="9"><div class="diagram-body"><span>node</span></div></div>' +
      '<div data-line="10" data-line-end="11">x <div class="transclusion"><p data-line="0" data-line-end="2">inner</p></div></div></main>';
    const root = document.getElementById("content");
    const cell = textOf(root, "cell");
    expect(selectionLines(select(cell, 0, cell, 2), root)).toEqual({ start: 1, end: 3 });
    const node = textOf(root, "node");
    expect(selectionLines(select(node, 0, node, 2), root)).toEqual({ start: 5, end: 8 });
    const inner = textOf(root, "inner");
    expect(selectionLines(select(inner, 0, inner, 3), root)).toEqual({ start: 10, end: 10 });
    expect(generatedBlock(textOf(root, "x "))).toBeNull();
  });

  it("does not cover a line the selection only reaches the start of, inside a block as well as between blocks", () => {
    // a fenced block: fence 2, `x` 3, `y` 4, closing fence 5
    const root = page("intro\n\n```\nx\ny\n```\n");
    const code = textOf(root, "x");
    expect(code.data).toBe("x\ny\n");
    // `x` and its line break: the selection ends where `y` starts
    expect(selectionLines(select(code, 0, code, 2), root)).toEqual({ start: 3, end: 3 });
    // `x\ny\n`: it ends where the closing fence starts
    expect(selectionLines(select(code, 0, code, 4), root)).toEqual({ start: 3, end: 4 });
    // up to the middle of `y`: the line is covered
    expect(selectionLines(select(code, 0, code, 3), root)).toEqual({ start: 3, end: 4 });
  });

  it("applies the same rule to the lines of a paragraph", () => {
    const root = page("a\nb\nc\n");
    const node = textOf(root, "c");
    const first = textOf(root, "a");
    expect(selectionLines(select(first, 0, node, node.data.indexOf("c")), root)).toEqual({ start: 0, end: 1 });
    expect(selectionLines(select(first, 0, node, node.data.indexOf("c") + 1), root)).toEqual({ start: 0, end: 2 });
  });

  it("starts the lines of a fenced block after its fence and those of an indented block at its first line", () => {
    const fenced = page("```\nx\ny\n```\n");
    expect(fenced.querySelector("pre").hasAttribute("data-fence")).toBe(true);
    const fx = textOf(fenced, "x");
    expect(sourcePoint(fx, 0).line).toBe(1);
    expect(selectionLines(select(fx, 0, fx, 1), fenced)).toEqual({ start: 1, end: 1 });
    const indented = page("    x\n    y\n");
    expect(indented.querySelector("pre").hasAttribute("data-fence")).toBe(false);
    const ix = textOf(indented, "x");
    expect(sourcePoint(ix, 0).line).toBe(0);
    expect(sourcePoint(ix, ix.data.indexOf("y")).line).toBe(1);
    expect(selectionLines(select(ix, 0, ix, 1), indented)).toEqual({ start: 0, end: 0 });
    // the end of the selection at the start of a line of an indented block does not cover that line
    expect(selectionLines(select(ix, 0, ix, ix.data.indexOf("y")), indented)).toEqual({ start: 0, end: 0 });
  });

  it("sends no word the host would refuse, only the line", () => {
    const long = "字".repeat(MAX_WORD + 1);
    const root = page(`${long}\n\nshort ${"a".repeat(MAX_WORD)}\n`);
    const point = sourcePoint(textOf(root, long), 5);
    expect(point).toEqual({ line: 0, word: null, occurrence: 0, offset: 0 });
    // the longest word that is allowed is still sent
    const p = textOf(root, "short");
    expect(sourcePoint(p, p.data.indexOf("a") + 1)).toMatchObject({ line: 2, word: "a".repeat(MAX_WORD), offset: 1 });
  });

  it("does not take a generated block for selected when the selection only ends at its start", () => {
    document.body.innerHTML =
      '<main id="content"><p data-line="0" data-line-end="1">before</p>' +
      '<div class="view-block" data-line="2" data-line-end="6"><table><tr><td>cell</td></tr></table></div>' +
      '<p data-line="7" data-line-end="8">after</p></main>';
    const root = document.getElementById("content");
    const before = textOf(root, "before");
    const block = root.querySelector(".view-block");
    // up to the start of the block, as the end of a triple click is
    expect(selectionLines(select(before, 0, block, 0), root)).toEqual({ start: 0, end: 0 });
    expect(selectionLines(select(before, 0, textOf(root, "cell"), 0), root)).toEqual({ start: 0, end: 0 });
    // some of its content is in
    expect(selectionLines(select(before, 0, textOf(root, "cell"), 2), root)).toEqual({ start: 0, end: 5 });
    // and the same from the other side: starting where the block ends contains none of it
    const after = textOf(root, "after");
    expect(selectionLines(select(block, block.childNodes.length, after, 3), root)).toEqual({ start: 6, end: 7 });
  });

  it("takes the body of a callout without a blank line for the line it is on", () => {
    const root = page("> [!note] Title\n> body text\n");
    const body = textOf(root, "body text");
    expect(sourcePoint(body, 2).line).toBe(1);
    expect(selectionLines(select(body, 0, body, 4), root)).toEqual({ start: 1, end: 1 });
  });

  it("tells the lines of a paragraph by the marks of the renderer, also when a comment takes line breaks away", () => {
    const root = page("before %% hidden\nhidden %% after\nlast\n");
    const last = textOf(root, "last");
    expect(sourcePoint(last, 0).line).toBe(2);
    expect(selectionLines(select(last, 0, last, 4), root)).toEqual({ start: 2, end: 2 });
    const after = textOf(root, "after");
    expect(sourcePoint(after, 2).line).toBe(1);
    // comments at the end and several in a row
    const rows = page("alpha %% a\nb %% beta %% c\nd\ne %% gamma\ndelta\n");
    expect(sourcePoint(textOf(rows, "gamma"), 2).line).toBe(3);
    expect(sourcePoint(textOf(rows, "delta"), 1).line).toBe(4);
    expect(sourcePoint(textOf(rows, "beta"), 2).line).toBe(1);
  });

  // A table of selections: the document, the text where it starts and ends (and how far in), the lines it covers.
  const COVERS = [
    // an indented code block, the end of its text is not the line before it
    ["    x\n    y\n", ["x", 0], ["x\ny\n", 4], { start: 0, end: 1 }],
    ["    x\n    y\n", ["x", 0], ["x\ny\n", 2], { start: 0, end: 0 }],
    // a fenced one: fence 0, x 1, y 2, fence 3
    ["```\nx\ny\n```\n", ["x", 0], ["x\ny\n", 4], { start: 1, end: 2 }],
    ["```\nx\ny\n```\n", ["x", 0], ["x\ny\n", 2], { start: 1, end: 1 }],
    // a paragraph, a list
    ["a\nb\nc\n", ["a", 0], ["c", 1], { start: 0, end: 2 }],
    ["- one\n- two\n- three\n", ["one", 1], ["three", 2], { start: 0, end: 2 }],
  ];

  for (const [doc, [from, fromAt], [to, toAt], expected] of COVERS) {
    it(`covers ${JSON.stringify(expected)}: ${JSON.stringify(doc)} from ${JSON.stringify(from)}+${fromAt} to ${JSON.stringify(to)}+${toAt}`, () => {
      const root = page(doc);
      const a = textOf(root, from.replace(/\n$/, ""));
      const b = textOf(root, to.replace(/\n$/, ""));
      expect(selectionLines(select(a, fromAt, b, toAt), root)).toEqual(expected);
    });
  }

  it("covers the lines between the ends whatever order the page has its blocks in (footnotes are moved to the end)", () => {
    const root = page("intro[^1]\n\n[^1]: footnote words\n\nlast paragraph\n");
    const blocks = [...root.querySelectorAll("[data-line]")];
    // the footnote of line 2 is drawn after the paragraph of line 4
    const order = blocks.map((b) => Number(b.dataset.line));
    expect(order.indexOf(2)).toBeGreaterThan(order.indexOf(4));
    const intro = textOf(root, "intro");
    const note = textOf(root, "footnote words");
    // the paragraph on line 4 is drawn between the two: it is selected as well
    expect(selectionLines(select(intro, 0, note, 4), root)).toEqual({ start: 0, end: 4 });
    const last = textOf(root, "last paragraph");
    expect(selectionLines(select(last, 0, note, 4), root)).toEqual({ start: 2, end: 4 });
  });

  it("gives the text of a code span over lines the line it is on", () => {
    const root = page("before `one\ntwo` after\nlast\n");
    const code = root.querySelector("code");
    expect(code.querySelector("[data-nl]")).not.toBeNull();
    const two = [...code.childNodes].filter((n) => n.nodeType === 3).pop();
    expect(two.data).toBe("two");
    expect(sourcePoint(two, 1).line).toBe(1);
    expect(sourcePoint(textOf(root, "last"), 1).line).toBe(2);
    expect(sourcePoint(textOf(root, "one"), 1).line).toBe(0);
  });

  it("counts a word after a code span over lines as the second of its line, and never a mark twice", () => {
    const root = page("before `one\ntwo` two\n");
    const last = lastText(root.querySelectorAll("p")[0]);
    expect(last.data).toBe(" two");
    expect(sourcePoint(last, 2)).toEqual({ line: 1, word: "two", occurrence: 1, offset: 1 });
    // a mark for the line is in the code span only: none follows it
    expect(root.querySelectorAll("[data-nl]")).toHaveLength(1);
  });

  it("does not count what the page makes up: the number of a footnote, its way back, a callout title nobody wrote", () => {
    const root = page("1 [^a] 1\n\n[^a]: note 1\n");
    const second = lastText(root.querySelector("p"));
    expect(sourcePoint(second, 1)).toEqual({ line: 0, word: "1", occurrence: 1, offset: 0 });
    const note = textOf(root, "note");
    expect(sourcePoint(note, 6)).toMatchObject({ word: "1", occurrence: 0 });
    const callout = page("> [!tip]\n> only body\n");
    expect(callout.querySelector(".callout-title").hasAttribute("data-generated")).toBe(true);
    expect(sourcePoint(textOf(callout, "only body"), 2)).toMatchObject({ line: 1, word: "only", occurrence: 0 });
  });

  it("counts the occurrence of a word over all the elements that show its line, as the cells of a table row", () => {
    const root = page("| hello | hello |\n| --- | --- |\n| hello | x |\n");
    const cells = [...root.querySelectorAll("tr")[0].querySelectorAll("th")];
    expect(sourcePoint(firstText(cells[0]), 2)).toMatchObject({ line: 0, word: "hello", occurrence: 0 });
    expect(sourcePoint(firstText(cells[1]), 2)).toMatchObject({ line: 0, word: "hello", occurrence: 1 });
    // another row has its own line
    const other = [...root.querySelectorAll("tbody tr")[0].querySelectorAll("td")];
    expect(sourcePoint(firstText(other[0]), 1)).toMatchObject({ line: 2, word: "hello", occurrence: 0 });
    expect(sourcePoint(firstText(other[1]), 0)).toMatchObject({ line: 2, word: "x", occurrence: 0 });
  });
});
