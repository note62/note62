// @vitest-environment jsdom
import { describe, expect, it } from "vitest";
import { render } from "./helpers.js";

// The renderer must say, for every block it draws, on which source line its shown text starts (`data-line`) and
// where the block ends (`data-line-end`, exclusive), because the editor jumps there (docs/04). A plugin that removes
// or adds lines (a callout header, a comment, the frontmatter) has to keep them right itself.

const DOCUMENTS = {
  paragraphs: "First paragraph\nsecond line\n\nSecond paragraph\n",
  headings: "# Heading one\n\nText\n\nSetext heading\n==============\n\n## Heading two\n",
  lists: "- alpha\n- beta\n  - nested gamma\n  - nested delta\n- epsilon\n\n1. one\n2. two\n",
  tasks: "- [ ] open task\n- [x] done task\n  continued line\n",
  quote: "> quoted line\n> second quoted\n\nafter quote\n",
  calloutWithBody: "> [!note] Title here\n> body text\n> more body\n\nafter callout\n",
  calloutWithoutBody: "> [!tip] Only title\n\nafter\n",
  calloutBlankLine: "> [!warning]- Folded\n>\n> body after blank\n",
  calloutNested: "> [!info] Outer\n> outer body\n>\n> > nested quote\n",
  fence: "intro\n\n```js\nconst a = 1;\nconst b = 2;\n```\n\noutro\n",
  indentedCode: "intro\n\n    code one\n    code two\n\noutro\n",
  table: "| head a | head b |\n| --- | --- |\n| cell a | cell b |\n| cell c | cell d |\n",
  blockComment: "before\n\n%% a hidden\ncomment %%\n\nafter comment\n",
  inlineComment: "%% hidden %% shown text\n\nnext paragraph\n",
  commentOverLines: "%% a hidden\nmultiline comment %% shown text\nsecond shown line\n\nnext paragraph\n",
  commentInMiddle: "before %% hidden\nhidden %% after\nlast\n\nnext paragraph\n",
  commentAtEnd: "first line\nsecond line %% trailing\ncomment %%\n\nnext paragraph\n",
  commentsInARow: "alpha %% a\nb %% beta %% c\nd\ne %% gamma\ndelta\n\nnext paragraph\n",
  commentInList: "- item %% x\ny %% tail\n  continued\n- second item\n",
  hardBreaks: "line one  \nline two\\\nline three\n",
  inlineCodeOverLines: "before `one\ntwo` after\nlast\n\nnext paragraph\n",
  linkOverLines: "see [a link\nover lines](target.md) after\nlast\n\nnext paragraph\n",
  mathOverLines: "inline $x +\ny$ after\nlast\n\nnext paragraph\n",
  tightListLeadingComment: "- %% hidden\n  hidden %% hello\n  last\n- next\n",
  looseListLeadingComment: "- %% hidden\n  hidden %% hello\n  last\n\n- next\n",
  calloutLeadingComment: "> [!note] Title\n> %% hidden\n> hidden %% hello\n> last\n",
  calloutBodyComment: "> [!note] Title\n> before %% hidden\n> hidden %% after\n> last\n",
  quoteComment: "> before %% hidden\n> hidden %% after\n> last\n",
  toc: "# Chapter\n\n${toc}\n\n## Section\n\ntext\n",
  list: "- item one\n\n  second paragraph of one\n- item two\n",
  frontmatter: "---\ntitle: x\ntags: [a]\n---\n\nBody after frontmatter\n",
  math: "before\n\n$$\nx^2\n$$\n\nafter math\n",
  html: "text\n\n<div>raw html</div>\n\nafter html\n",
  footnote: "A note[^1]\n\n[^1]: footnote text\n",
  mixed: "# Title\n\n> [!note] Callout\n> body one\n\n- item one\n- item two\n\n%% c %%\n\nparagraph\n\n```\ncode\n```\n",
};

/** The first word the block shows itself (not that of a block inside it), or null. */
function ownFirstWord(el) {
  const walker = el.ownerDocument.createTreeWalker(el, 0x4 | 0x1, {
    acceptNode(n) {
      if (n === el) return 3;
      if (n.nodeType === 3) return 1;
      return n.hasAttribute("data-line") || n.classList.contains("callout-title") ? 2 : 3;
    },
  });
  for (let n = walker.nextNode(); n; n = walker.nextNode()) {
    const m = /[\p{L}\p{N}]+/u.exec(n.data);
    if (m) return m[0];
  }
  return null;
}

describe("data-line of every block", () => {
  for (const [name, text] of Object.entries(DOCUMENTS)) {
    it(`points at the source line where the shown text starts: ${name}`, () => {
      document.body.innerHTML = `<main>${render(text, { lineMarks: true })}</main>`;
      const lines = text.split("\n");
      const blocks = [...document.querySelectorAll("[data-line]")];
      expect(blocks.length).toBeGreaterThan(0);
      for (const el of blocks) {
        const start = Number(el.dataset.line);
        const end = Number(el.dataset.lineEnd);
        expect(Number.isInteger(start) && start >= 0, `${el.outerHTML.slice(0, 60)}`).toBe(true);
        expect(end, `${el.tagName} ends after it starts`).toBeGreaterThan(start);
        expect(end).toBeLessThanOrEqual(lines.length);
        const word = ownFirstWord(el);
        if (word === null) continue;
        // the word is on the first line of the block, or on a later line of it (a marker line, a fence)
        const own = lines.slice(start, end);
        expect(own.some((l) => l.includes(word)), `${el.tagName} "${word}" is not in lines ${start}-${end}: ${JSON.stringify(own)}`).toBe(true);
        // and the block does not start on a line that only holds what is not shown of it
        expect(lines[start].trim(), `${el.tagName} starts on an empty line`).not.toBe("");
        // display math starts with its `$$` line, like a fence: only the end of its text is on a later line
        if ((el.tagName === "P" || el.tagName === "LI" || /^H[1-6]$/.test(el.tagName)) && !el.querySelector(".katex")) {
          expect(lines[start].includes(word), `${el.tagName} "${word}" is not on its first line ${start}: ${lines[start]}`).toBe(true);
        }
      }
    });
  }
});

describe("the marks of the lines inside a block", () => {
  /** The first word after `mark` inside `block`, or null when the block ends first. */
  function wordAfter(mark, block) {
    const walker = document.createTreeWalker(block, 0x4);
    walker.currentNode = mark;
    for (let n = walker.nextNode(); n; n = walker.nextNode()) {
      const m = /[\p{L}\p{N}]+/u.exec(n.data);
      if (m) return m[0];
    }
    return null;
  }

  for (const [name, text] of Object.entries(DOCUMENTS)) {
    it(`puts the text after every mark on the line the mark says: ${name}`, () => {
      document.body.innerHTML = `<main>${render(text, { lineMarks: true })}</main>`;
      const lines = text.split("\n");
      for (const mark of document.querySelectorAll("[data-nl]")) {
        const block = mark.closest("[data-line]");
        expect(block, "a mark is inside a block with a line").not.toBeNull();
        const line = Number(block.dataset.line) + Number(mark.dataset.nl);
        const word = wordAfter(mark, block);
        if (word !== null) expect(lines[line].includes(word), `"${word}" after a mark for line ${line}: ${lines[line]}`).toBe(true);
      }
    });
  }

  it("has a mark for every line of a paragraph, and none in an embedded note or in code", () => {
    document.body.innerHTML = `<main>${render("a\nb\nc\n\n```\nx\ny\n```\n", { lineMarks: true })}</main>`;
    expect([...document.querySelectorAll("p [data-nl]")].map((m) => m.dataset.nl)).toEqual(["1", "2"]);
    expect(document.querySelectorAll("pre [data-nl]")).toHaveLength(0);
    const nested = render("![[Inner]]\n", { lineMarks: true, links: { Inner: "Inner.md" }, notes: { "Inner.md": "x\ny\n" } });
    expect(nested).not.toContain("data-nl");
  });
});

describe("the marks of the lines in the text of a token", () => {
  // the line a word is on, as the marks say it: the line of the block and the lines since its first line
  function lineOf(html, word, lines) {
    document.body.innerHTML = `<main>${html}</main>`;
    const walker = document.createTreeWalker(document.body, 0x4);
    let line = null;
    const stack = [];
    let node;
    while ((node = walker.nextNode())) stack.push(node);
    for (const n of stack) {
      if (!n.data.includes(word)) continue;
      const block = n.parentElement.closest("[data-line]");
      let rel = 0;
      // the last mark before the text node, inside the block
      for (const mark of block.querySelectorAll("[data-nl]")) {
        if (mark.compareDocumentPosition(n) & 4) rel = Number(mark.dataset.nl);
      }
      line = Number(block.dataset.line) + rel;
      break;
    }
    expect(lines[line], `"${word}" on line ${line}`).toContain(word);
    return line;
  }

  // the document, and the words that must be on the line that the marks give them
  const CASES = [
    ["before `one\ntwo` after\nlast\n", ["one", "two", "after", "last"]],
    ["`a\nb\nc` d\ne\n", ["a", "c", "d", "e"]],
    ["`  a\nb  ` d\ne\n", ["a", "b", "d", "e"]],
    ["x ``one\ntwo ` three\nfour`` y\nlast\n", ["one", "four", "y", "last"]],
    ["%% c\nc %% `a\nb` c\nlast\n", ["a", "b", "last"]],
    ["see [a link\nover lines](target.md) after\nlast\n", ["link", "over", "after", "last"]],
    ["- item `a\n  b` tail\n  last\n", ["a", "b", "tail", "last"]],
  ];

  for (const [text, words] of CASES) {
    it(`gives every word the line of the source: ${JSON.stringify(text)}`, () => {
      const lines = text.split("\n").map((l) => l.replace(/^\s*(- |> )?/, ""));
      const html = render(text, { lineMarks: true });
      for (const word of words) lineOf(html, word, lines);
    });
  }
});

describe("the cost of the marks", () => {
  /** The time of rendering the same text `times` times, the least of a few runs. */
  function timeOf(text) {
    let best = Infinity;
    for (let run = 0; run < 3; run++) {
      const t0 = performance.now();
      render(text, { lineMarks: true });
      best = Math.min(best, performance.now() - t0);
    }
    return best;
  }

  it("grows with the text, not with its square: twice the text takes about twice the time", () => {
    const small = timeOf("*a* ".repeat(20_000) + "\n");
    const large = timeOf("*a* ".repeat(40_000) + "\n");
    // linear is 2; a search for the next line break from every token is 4
    expect(large / small).toBeLessThan(3.2);
  });
});
