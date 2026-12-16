// @vitest-environment jsdom
import { describe, expect, it } from "vitest";
import { lineElement, selectionLines, sourcePoint } from "../src/selection.js";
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
  document.body.innerHTML = `<main id="content">${render(text, env)}</main>`;
  return document.getElementById("content");
}

/** The text node of `root` whose text contains `needle`. */
function textOf(root, needle, exact = false) {
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  for (let n = walker.nextNode(); n; n = walker.nextNode()) if (exact ? n.data.trim() === needle : n.data.includes(needle)) return n;
  throw new Error(`no text ${needle}`);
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
});
