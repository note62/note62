// A corpus of generated documents with the words that the page shows on each line of them, to hold the editor to
// (docs/04, "Výběr a vstup do editace"): Web/test/fixtures/visible-lines-generated.json.
//
//   node scripts/visible-corpus.mjs           write the fixture
//   node scripts/visible-corpus.mjs --check   fail when the fixture is not what the renderer gives now
//
// The documents are put together at random (a seed makes it the same each time) from a grammar of the inline and the
// block constructs of the notes. The words of each line come from the rendered page, the same way as `visibleWords` of
// the page finds them for a click; `Packages/EditorKit/Tests/EditorKitTests/VisibleLinesCorpusTests.swift` finds the
// same words in the source with `VisibleLine`, and every difference is a click that would land on the wrong word.

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { textMap } from "../src/selection.js";

export const SEED = 632;
export const COUNT = 400;

/**
 * Where the editor and the page differ and cannot reasonably be made to agree: the grammar leaves these out, and each is
 * here with the reason and the words the editor finds (`editor`, by line). The Swift test checks that the page and the
 * editor still differ as written, so a difference that goes away has to be taken out of this list.
 */
export const KNOWN = [
  {
    name: "a bare address in emphasis",
    reason: "the page makes the address swallow the closing delimiter, so the emphasis is not one; the tokenizer of the editor pairs the delimiters",
    doc: "_https://example.org/a1_ x\n",
    editor: { "0": ["https", "example", "org", "a1", "x"] },
  },
  {
    name: "emphasis around a comment only",
    reason: "markdown-it pairs the delimiters of an emphasis that holds only a comment with later ones; the editor reads each line alone",
    doc: "**%% c %%** foo**alpha**bar gamma\n",
    editor: { "0": ["fooalphabar", "gamma"] },
  },
  {
    name: "a formula right inside emphasis",
    reason: "the page does not read a formula that stands right inside the delimiters of emphasis, MarkdownKit does",
    doc: "_$x^2$_ end\n",
    editor: { "0": ["end"] },
  },
  {
    name: "a line that starts a block of raw HTML",
    reason: "an HTML block is drawn but has no source lines in the page, so none of its words can be clicked",
    doc: "<!-- c --> shown here\n",
    editor: { "0": ["shown", "here"] },
  },
  {
    name: "four tildes at the start of a line",
    reason: "markdown-it opens a fenced block, the tokenizer of the editor reads the tildes as the marks of a strikethrough",
    doc: "~~~~two~~~~ x\n",
    editor: { "0": ["x"] },
  },
  {
    name: "emphasis that cannot close on its line",
    reason: "markdown-it pairs a delimiter with one on a later line of the paragraph; the editor reads each line alone",
    doc: "**world  **\n***alpha*** ![[pic.png]] foo**beta**bar\n",
    editor: { "0": ["world"], "1": ["alpha", "foobetabar"] },
  },
  {
    name: "an embed that is not there",
    reason: "the page shows the text of an embed of a note that does not exist, the editor does not know whether it does",
    doc: "![[missing]] end\n",
    editor: { "0": ["end"] },
  },
  {
    name: "a footnote defined twice",
    reason: "markdown-it draws one of the definitions (the last), the editor draws every one",
    doc: "a[^n]\n\n[^n]: first\n\n[^n]: second\n",
    editor: { "0": ["a"], "2": ["first"], "4": ["second"] },
  },
  {
    name: "a comment that is opened and not closed in its paragraph",
    reason: "the page leaves an unclosed `%%` as text; the tokenizer of the editor goes on with the comment over the next lines until a `%%`",
    doc: "a \\%% b %%\n\nc %% d %%\n",
    editor: { "2": ["d"] },
  },
  {
    name: "a dollar sign that is not a formula",
    reason: "the page reads a `$` that cannot open a formula as text; the tokenizer of the editor pairs it with the next `$`",
    doc: "==\\$a$== ![x](y.png) \\$c$\n",
    editor: { "0": ["a"] },
  },
  {
    name: "a link over lines",
    reason: "the tokenizer of the editor finds the elements of one line only, so the address of the link is a word of its second line",
    doc: "[a link\nover lines](target.md) end\n",
    editor: { "0": ["a", "link"], "1": ["over", "lines", "target", "md", "end"] },
  },
];

/** The environment of every document: the notes and pictures the links can name. */
export const ENV = {
  notePath: "Note.md",
  lineMarks: true,
  srcPos: true,
  links: { Page: "Page.md", Other: "Other.md", "pic.png": "pic.png" },
};

/** A small random generator (mulberry32): the same seed gives the same numbers. */
function generator(seed) {
  let a = seed >>> 0;
  const next = () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
  const pick = (list) => list[Math.floor(next() * list.length)];
  const chance = (p) => next() < p;
  const int = (lo, hi) => lo + Math.floor(next() * (hi - lo + 1));
  return { next, pick, chance, int };
}

const WORDS = ["hello", "world", "alpha", "beta", "gamma", "one", "two", "x", "hello_world", "snake_case", "a1", "žluťoučký", "kůň", "٣", "日本語", "e\u0301"];
const PUNCT = "!\"#$%&'()*+,-./:;<=>?@[\\]^_`{|}~".split("");

/** The inline constructs: each makes a piece of a line, `r` is the generator, `defs` collects what a piece needs added. */
function inlinePieces(r, defs) {
  const word = () => r.pick(WORDS);
  const text = () => Array.from({ length: r.int(1, 3) }, word).join(" ");
  const piece = (depth) => {
    const kinds = [
      () => word(),
      () => word(),
      () => text(),
      // escapes of every ASCII punctuation, alone and inside a word
      () => `\\${r.pick(PUNCT)}`,
      () => `${word()}\\${r.pick(PUNCT)}${word()}`,
      () => `\\${r.pick(["*", "_", "[", "]", "`", "#"])}${word()}\\${r.pick(["*", "_", "]"])}`,
      // an opener of every construct, escaped: the text of it is shown as written
      () => `\\<!-- ${word()} -->`,
      () => `\\\\<!-- ${word()} -->`,
      () => `\\<b>${word()}\\</b>`,
      () => `\\[${word()}](${word()}.md)`,
      () => `\\![${word()}](${word()}.png)`,
      () => `\\[[Page]]`,
      // a comment and backticks of other lengths: a run that does not match opens no code span
      () => `\`\`${word()} \`${word()}\` ${word()}\`\``,
      // `\\%% x %%` leaves a `%%` that opens nothing for the page and a comment that goes on for the editor (known)
      () => `\\%${word()}\\%`,
      () => `\\$${word()}\\$`,
      () => `\\#${word()}`,
      () => `\\@2026-12-11`,
      () => `\\^[${word()}]`,
      () => `\\[^n] ${word()}`,
      () => `\\==${word()}==`,
      () => `\\~~${word()}~~`,
      () => `\\<http://example.com/${word()}>`,
      () => `\\\`${word()}\\\``,
      () => `\\*${word()}*`,
      // brackets inside a label, a note and an address
      () => `^[${word()} [${word()}] ${word()}]`,
      () => `^[${word()} \\] ${word()}]`,
      () => `^[${word()} \`]\` ${word()}]`,
      () => `[${word()} [${word()}] ${word()}](${word()}.md)`,
      () => `[${word()} \\[ ${word()}](${word()}.md)`,
      () => `[${word()} \`]\`](${word()}.md)`,
      () => `[${word()}](${word()}\\(1\\).md)`,
      // entities
      () => r.pick(["&amp;", "&lt;", "&gt;", "&quot;", "&#35;", "&#65;", "&#x41;", "&copy;", "&nbsp;"]),
      () => `${word()}&amp;${word()}`,
      // addresses
      () => `<http://example.com/${word()}>`,
      // a bare address swallows what follows it up to a space: not inside emphasis, which could not close
      () => (depth === 0 ? `https://example.org/${word()}` : word()),
      () => `<mailto:${word()}@example.com>`,
      // code
      () => `\`${text()}\``,
      () => `\`\`${word()} \` ${word()}\`\``,
      () => `\`\`\`${word()}\`\`\``,
      () => `\`\\${r.pick(PUNCT.filter((c) => c !== "`"))}${word()}\``,
      () => `\`${word()} %% ${word()} %%\``,
      () => `\`<!-- ${word()} -->\``,
      () => `\`[${word()}](${word()}.md)\``,
      // emphasis, nested into each other
      () => `*${depth < 2 ? piece(depth + 1) : word()}*`,
      () => `_${depth < 2 ? piece(depth + 1) : word()}_`,
      () => `**${depth < 2 ? piece(depth + 1) : word()}**`,
      () => `__${word()}__`,
      () => `***${word()}***`,
      () => {
        // four tildes at the start of a line open a fenced block: strikethrough does not hold another one
        const inner = depth < 2 ? piece(depth + 1) : word();
        return `~~${inner.startsWith("~") ? word() : inner}~~`;
      },
      () => `==${depth < 2 ? piece(depth + 1) : word()}==`,
      () => `foo**${word()}**bar`,
      () => `snake_${word()}_case`,
      // links and pictures of every kind
      () => `[${text()}](${word()}.md)`,
      () => `[${word()}](<${word()} ${word()}.md>)`,
      () => `[${word()}](${word()}.md "${word()}")`,
      () => `![${text()}](${word()}.png)`,
      () => `![${word()}](${word()}.png "${word()}")`,
      () => {
        defs.add(`[ref]: http://example.com/${word()} "${word()}"`);
        return r.pick(["[ref]", "[ref][]", `[${word()}][ref]`, `![${word()}][ref]`]);
      },
      () => `[[${r.pick(["Page", "Other", "Nowhere"])}]]`,
      () => `[[${r.pick(["Page", "Other"])}|${text()}]]`,
      () => `[[Page#${word()}]]`,
      () => `[[Page#${word()}|${word()}]]`,
      () => `![[pic.png]]`,
      () => `![[pic.png|${r.pick(["200", word()])}]]`,
      // footnotes
      () => {
        // a label defined twice keeps its first definition
        if (![...defs].some((def) => def.startsWith("[^n]:"))) defs.add(`[^n]: ${text()}`);
        return `${word()}[^n]`;
      },
      // comments
      // a comment is all that is inside emphasis: the page reads such delimiters another way than the editor
      () => (depth === 0 ? `%% ${text()} %%` : word()),
      () => (depth === 0 ? `<!-- ${text()} -->` : word()),
      // raw HTML
      () => `<span class="c">${word()}</span>`,
      () => `<b>${word()}</b> ${word()}`,
      () => `<i>${depth < 2 ? piece(depth + 1) : word()}</i>`,
      // more addresses, a note in a line, a break of the line
      () => (depth === 0 ? `www.example.com/${word()}` : word()),
      () => `^[${text()}]`,
      () => `${word()}<br>${word()}`,
      // formulas
      // the page does not read a formula that stands right inside the delimiters of emphasis
      () => (depth === 0 ? `$${r.pick(["x", "y", "a1", "hello"])}+${r.pick(["x", "y", "two"])}$` : word()),
      () => (depth === 0 ? `$x^2$` : word()),
      // tags, dates, badges
      () => `#${word()}`,
      () => `@2026-12-11`,
      () => `[${word()}]{.badge .${r.pick(["red", "green", "blue"])}}`,
    ];
    // a `|` in a cell of a table is the end of the cell
    for (;;) {
      const before = [...defs];
      const made = r.pick(kinds)();
      if (!(r.noPipe && made.includes("|"))) return made;
      // a piece that is thrown away takes back what it asked to be defined
      defs.clear();
      before.forEach((def) => defs.add(def));
    }
  };
  return { piece, word, text };
}

/** One line of inline content: pieces with a space between. */
function inlineLine(r, defs, max = 4) {
  const { piece, word } = inlinePieces(r, defs);
  const line = Array.from({ length: r.int(1, max) }, () => piece(0)).join(" ");
  // a line that starts with an HTML comment starts a block of raw HTML, which the page does not map to lines
  return line.startsWith("<!--") ? `${word()} ${line}` : line;
}

/** A line of a cell of a table: no `|` in it. */
function cellLine(r, defs) {
  r.noPipe = true;
  try {
    return inlineLine(r, defs);
  } finally {
    r.noPipe = false;
  }
}

/** A block of the document: its lines. */
function block(r, defs) {
  const { word, text } = inlinePieces(r, defs);
  const line = () => inlineLine(r, defs);
  const kinds = [
    () => [line()],
    () => [line(), line()],
    () => [line(), line(), line()],
    // a paragraph with a comment or code over lines, and a link over lines
    () => [`${word()} %% ${word()}`, `${word()} %% ${line()}`, word()],
    () => [`${word()} \`${word()}`, `${word()}\` ${word()}`, word()],
    () => [`${word()} \``, `${word()} \` ${word()}`, word()],
    () => [`${word()} \`${word()} `, `${word()}\` ${word()}`, word()],
    () => [`%% ${word()}`, `${word()} %% ${line()}`, word()],
    () => [`${word()} <!-- ${word()}`, `${word()} --> ${line()}`, word()],
    // a comment and backticks of other lengths: a run that has no pair of its own length opens no code span. It stands in a
    // paragraph of one line: a lone backtick pairs with one on a later line for the page and not for the editor
    () => [`${word()} %% \` ${word()} %% \`\` ${word()}`],
    // headings
    () => [`${"#".repeat(r.int(1, 4))} ${line()}`],
    () => [text(), r.pick(["===", "---"])],
    // lists
    () => [`- ${line()}`, `- ${line()}`],
    () => [`- ${line()}`, `  - ${line()}`, `- ${line()}`],
    () => [`1. ${line()}`, `2. ${line()}`],
    () => [`- [ ] ${line()}`, `- [x] ${line()} ^id`, `- [@] ${line()}`],
    () => [`- %% ${word()}`, `  ${word()} %% ${line()}`, `  ${word()}`, `- ${line()}`],
    () => [`- ${line()}`, "", `- ${line()}`],
    // a hard break of a line, in a list item and in a paragraph
    () => [`${word()}  `, line()],
    () => [`${word()}\\`, line()],
    () => [`- ${word()}  `, `  ${line()}`],
    // tasks with their dates, priorities and repeats, which the page draws as chips
    () => [`- [ ] ${line()} @2026-12-11`],
    () => [`- [x] ${word()} done:2026-12-10 !! every week`, `- [@] @2026-12-11 09:30 ${word()} !`],
    () => [`- [ ] @2026-12-11 ${word()} @2026-12-12 !!! every 2 days ${line()}`],
    () => [`- [ ] [${word()} @2026-12-11](${word()}.md) \`@2026-12-11\` *@2026-12-11* ~~!!~~`],
    () => [`- [ ] ${word()} every mon,wed ${word()} done:2026-12-10 ^id`],
    () => [`- [ ] \\@2026-12-11 \\!! ${word()} every\\ week`],
    // quotes and callouts
    () => [`> > ${line()}`, `> ${line()}`],
    () => [`> [!${r.pick(["custom", "you", "agent"])}]{.${r.pick(["red", "blue"])}} ${text()}`, `> ${line()}`],
    () => [`> [!note]+ ${text()}`, `> ${line()}`],
    () => [`> ${line()}`, `> ${line()}`],
    () => [`> [!note] ${text()}`, `> ${line()}`],
    () => [`> [!${r.pick(["tip", "warning", "info", "quote"])}]`, `> ${line()}`],
    () => [`> [!note]- ${text()}`, `> %% ${word()}`, `> ${word()} %% ${line()}`],
    // tables
    () => {
      const cell = () => cellLine(r, defs);
      return [`| ${cell()} | ${cell()} |`, "| --- | --- |", `| ${cell()} | ${cell()} |`];
    },
    () => [`| ${word()} | ${word()} |`, "| --- | --- |", `| ${word()} | ${word()} |`],
    () => [`| ${word()} | ${word()} \\| ${word()} |`, "|:--|--:|", `| ${word()} | ${word()} |`],
    // code
    () => ["```" + r.pick(["", "js", "html"]), `${text()} ${r.pick(["<!-- c -->", "%% c %%", "\\*", "[a](b)", "&amp;"])}`, "```"],
    () => [`    ${text()}`, `    ${word()} \\* ${word()}`],
    // a rule and a block formula
    () => ["---"],
    () => ["$$", `${word()}^2`, "$$"],
  ];
  return r.pick(kinds)();
}

/** The document `index` of the corpus. */
function document_(r) {
  const defs = new Set();
  const lines = [];
  for (let n = r.int(1, 4); n > 0; n--) {
    if (lines.length > 0) lines.push("");
    lines.push(...block(r, defs));
  }
  for (const def of defs) lines.push("", def);
  return lines.join("\n") + "\n";
}

/** The words of every line of the rendered `doc`, as `visibleWords` of the page finds them. */
export function wordsOf(doc, render, visibleWords, dom) {
  dom.body.innerHTML = `<main id="content">${render(doc, ENV)}</main>`;
  const shown = visibleWords(dom.getElementById("content"));
  const lines = doc.split("\n");
  lines.pop(); // what follows the last line break is not a line
  return lines.map((_, line) => shown.get(line) || []);
}

/**
 * The invariant of the positions the page carries (`plugins/srcpos.js`): the text that is directly in an element with a map
 * (`data-sm`) is what the map says, character for character: a run is what the source has at its position, an atomic one (an escape,
 * an entity, an address) has that many characters in the source, and the map does not say more text than the element has. The
 * problems are listed as `{ doc, line, column, shown, source }`; `checked` counts the runs that were looked at.
 */
export function sourcePositionProblems(doc, render, dom) {
  dom.body.innerHTML = `<main id="content">${render(doc, ENV)}</main>`;
  const lines = doc.split("\n");
  const problems = [];
  let checked = 0;
  for (const el of dom.querySelectorAll("#content [data-sm]")) {
    const block = el.closest("[data-line]");
    const direct = [...el.childNodes].filter((n) => n.nodeType === 3).map((n) => n.data).join("");
    let at = 0;
    for (const e of textMap(el)) {
      if (e.rel !== undefined) {
        const line = Number(block.getAttribute("data-line")) + e.rel;
        const shown = direct.slice(at, at + e.n);
        const source = (lines[line] || "").slice(e.col, e.col + (e.l || e.n));
        checked++;
        const same = e.l ? source.length === e.l && source !== "" : source === shown && shown.length === e.n;
        if (!same) problems.push({ doc, line, column: e.col, shown, source });
      }
      at += e.n;
    }
    if (at > direct.length) problems.push({ doc, line: -1, column: -1, shown: direct, source: `map of ${at} characters` });
  }
  return { problems, checked };
}

/** The corpus: `count` documents from `seed`, with the words of each of their lines. */
export function generateCorpus(render, visibleWords, dom, seed = SEED, count = COUNT) {
  const r = generator(seed);
  const documents = [];
  for (let i = 0; i < count; i++) {
    const doc = document_(r);
    documents.push({ doc, words: wordsOf(doc, render, visibleWords, dom) });
  }
  const known = KNOWN.map(({ name, reason, doc, editor }) => ({ name, reason, doc, page: wordsOf(doc, render, visibleWords, dom), editor }));
  return {
    about:
      "Generated by Web/scripts/visible-corpus.mjs (node scripts/visible-corpus.mjs): documents from a grammar of the constructs of a note, with the words the page shows on each line. Do not edit by hand.",
    seed,
    known,
    documents,
  };
}

export const FIXTURE = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../test/fixtures/visible-lines-generated.json");

/** The text of the fixture file for a corpus. */
export function serialize(corpus) {
  return JSON.stringify(corpus, null, 1) + "\n";
}

if (process.argv[1] && fileURLToPath(import.meta.url) === path.resolve(process.argv[1])) {
  console.warn = () => {}; // KaTeX warns about a character it has no metrics for
  const { JSDOM } = await import("jsdom");
  const window = new JSDOM("<!doctype html><body></body>").window;
  for (const name of ["Node", "Element", "NodeFilter", "document", "window"]) {
    globalThis[name] = name === "window" ? window : window[name];
  }
  const { renderMarkdown } = await import("../src/render.js");
  const { visibleWords } = await import("../src/selection.js");
  // `--seed N --count M` makes another corpus, to look for differences (the fixture is made from the default ones)
  const arg = (name, fallback) => (process.argv.includes(name) ? Number(process.argv[process.argv.indexOf(name) + 1]) : fallback);
  const text = serialize(generateCorpus(renderMarkdown, visibleWords, window.document, arg("--seed", SEED), arg("--count", COUNT)));
  if (process.argv.includes("--check")) {
    if (fs.readFileSync(FIXTURE, "utf8") !== text) {
      console.error("visible-lines-generated.json is not what the renderer gives: node scripts/visible-corpus.mjs");
      process.exit(1);
    }
    console.log("the corpus is current");
  } else {
    fs.writeFileSync(FIXTURE, text);
    console.log(`written: ${COUNT} documents`);
  }
}
