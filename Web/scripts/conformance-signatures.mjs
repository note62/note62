// Signatures of the preview (markdown-it with the configuration of the preview) for the conformance tests of
// MarkdownKit (issue #172): the examples of the CommonMark and GFM specs and the notes of Fixtures/SampleVault
// are rendered, and the blocks and inline elements that the editor and the index depend on are counted.
// MarkdownKitTests compares the counts with what MarkdownKit finds in the same inputs
// (Packages/MarkdownKit/Tests/MarkdownKitTests/ConformanceSupport.swift counts the same way: keep both in step).
//
//   node scripts/conformance-signatures.mjs          writes Fixtures/Conformance/markdown-it-signatures.json
//   node scripts/conformance-signatures.mjs --check  fails when the file is not what the renderer gives now

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { renderMarkdown } from "../src/render.js";
import { buildIndex, envFor } from "./vault-index.mjs";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const conformance = path.join(root, "Fixtures/Conformance");
const vault = path.join(root, "Fixtures/SampleVault");
export const outputFile = path.join(conformance, "markdown-it-signatures.json");

const patterns = [
  ["h1", /<h1[\s>]/gi], ["h2", /<h2[\s>]/gi], ["h3", /<h3[\s>]/gi], ["h4", /<h4[\s>]/gi], ["h5", /<h5[\s>]/gi],
  ["h6", /<h6[\s>]/gi], ["codeBlock", /<pre[^>]*><code[\s>]/gi], ["code", /<code[\s>]/gi], ["hr", /<hr[\s/>]/gi],
  ["quote", /<blockquote[\s>]/gi], ["callout", /<(?:div|details) class="callout[ "]/gi], ["item", /<li[\s>]/gi], ["table", /<table[\s>]/gi],
  ["task", /<input[^>]*type="checkbox"|class="task-circle"/gi], ["em", /<em[\s>]/gi], ["strong", /<strong[\s>]/gi],
  ["del", /<(?:del|s)[\s>]/gi], ["link", /<a[\s>]/gi], ["image", /<img[\s>]/gi],
  ["mark", /<mark[\s>]/gi], ["math", /<span class="katex">/gi], ["footnote", /<sup class="footnote-ref">/gi],
];

// What the preview makes up and the Markdown has no element for: the table of contents, the notes under the
// line (the references to them stay and are counted), the content of an embedded note and the blocks of tasks and
// views. Their markup is taken out before the elements are counted, so it does not count as the note's own.
const generated = [
  /<nav class="table-of-contents"/g,
  /<section class="footnotes"/g,
  /<div class="transclusion[ "]/g,
  /<div class="tasks-block"/g,
  /<div class="view-block[ "]/g,
];

/** `html` without the elements that start at `pattern`, each up to its matching end tag. */
function withoutElements(html, pattern) {
  let result = html;
  for (let match = pattern.exec(result); match; match = pattern.exec(result)) {
    const tag = /^<(\w+)/.exec(match[0])[1];
    const tags = new RegExp(`<${tag}[\\s>]|</${tag}>`, "g");
    tags.lastIndex = match.index;
    let depth = 0;
    let end = result.length;
    for (let t = tags.exec(result); t; t = tags.exec(result)) {
      depth += t[0].startsWith("</") ? -1 : 1;
      if (depth === 0) {
        end = t.index + t[0].length;
        break;
      }
    }
    result = result.slice(0, match.index) + result.slice(end);
    pattern.lastIndex = match.index;
  }
  return result;
}

const startTag = /<[a-zA-Z][a-zA-Z0-9-]*(?:\s+[^\s"'>=/]+(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'>]+))?)*\s*\/?>/g;

/** `html` with the `<` inside quoted attribute values turned into `&lt;`, so that a tag written in an attribute
 *  (`<a title='<em>'>`) is not counted as an element. */
function withoutTagsInAttributes(html) {
  return html.replace(startTag, (tag) => tag.replace(/"[^"]*"|'[^']*'/g, (value) => value.replace(/</g, "&lt;")));
}

/** The counts of the elements in an HTML output; the same rules as `ConformanceSignature(html:)` in Swift. */
export function signature(rendered) {
  const html = generated
    .reduce(withoutElements, withoutTagsInAttributes(rendered))
    .replace(/<hr class="footnotes-sep">/g, "")
    // the reference to a footnote is a link to it, but one element of the Markdown: a footnote
    .replace(/(<sup class="footnote-ref">)<a[^>]*>[^<]*<\/a>/g, "$1");
  const counts = {};
  for (const [key, pattern] of patterns) counts[key] = (html.match(pattern) || []).length;
  counts.codeSpan = Math.max(counts.code - counts.codeBlock, 0);
  delete counts.code;
  counts.quote = Math.min(counts.quote, 1);
  return Object.fromEntries(Object.entries(counts).filter(([, n]) => n > 0));
}

function notes(dir, base = "") {
  const found = [];
  for (const entry of fs.readdirSync(path.join(dir, base), { withFileTypes: true }).sort((a, b) => (a.name < b.name ? -1 : 1))) {
    const rel = base ? `${base}/${entry.name}` : entry.name;
    if (entry.isDirectory()) found.push(...notes(dir, rel));
    else if (entry.name.endsWith(".md")) found.push(rel);
  }
  return found;
}

export function compute() {
  const result = {};
  for (const [prefix, file] of [["commonmark", "commonmark-0.31.2-spec.json"], ["gfm", "gfm-0.29-extensions.json"]]) {
    for (const example of JSON.parse(fs.readFileSync(path.join(conformance, file), "utf8"))) {
      result[`${prefix}:${example.example}`] = signature(renderMarkdown(example.markdown, { notePath: "Note.md" }));
    }
  }
  for (const example of JSON.parse(fs.readFileSync(path.join(conformance, "note62-extras.json"), "utf8"))) {
    result[`note62:${example.example}`] = signature(renderMarkdown(example.markdown, { notePath: "Note.md" }));
  }
  const index = buildIndex(vault);
  for (const rel of notes(vault)) {
    const text = fs.readFileSync(path.join(vault, rel), "utf8");
    result[`vault:${rel}`] = signature(renderMarkdown(text, envFor(index, rel, text)));
  }
  return result;
}

export function serialize(result) {
  return JSON.stringify(result, null, 1) + "\n";
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const text = serialize(compute());
  if (process.argv.includes("--check")) {
    if (!fs.existsSync(outputFile) || fs.readFileSync(outputFile, "utf8") !== text) {
      console.error("Fixtures/Conformance/markdown-it-signatures.json is out of date: run `node scripts/conformance-signatures.mjs`");
      process.exit(1);
    }
  } else {
    fs.writeFileSync(outputFile, text);
    console.log(`wrote ${outputFile}`);
  }
}
