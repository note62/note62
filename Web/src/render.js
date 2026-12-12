// Markdown -> HTML (no DOM needed, so it runs in Node tests and in the WKWebView bundle).
// Sanitising (DOMPurify) and DOM updates (morphdom) are done by the browser app, see app.js.

import MarkdownIt from "markdown-it";
import footnote from "markdown-it-footnote";
import anchor from "markdown-it-anchor";
import tocDoneRight from "markdown-it-toc-done-right";
import multimdTable from "markdown-it-multimd-table";
import bracketedSpans from "markdown-it-bracketed-spans";
import mark from "markdown-it-mark";
import katexPlugin from "@vscode/markdown-it-katex";

import commentsPlugin from "./plugins/comments.js";
import wikilinksPlugin from "./plugins/wikilinks.js";
import calloutsPlugin from "./plugins/callouts.js";
import tasksPlugin from "./plugins/tasks.js";
import viewsPlugin from "./plugins/views.js";
import { badgePlugin, blockIdPlugin, dataLinePlugin, fencesPlugin, linksPlugin, tagsPlugin } from "./plugins/blocks.js";
import { frontmatterSpan, own, slugify } from "./util.js";

const interop = (m) => (m && m.default ? m.default : m);

const esc = (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

// Bare addresses are links as in GFM (docs/02): `https://`, `ftp://`, `mailto:`, e-mail addresses and `www.`. Not
// fuzzy domains (`README.md` is a file, not a link) and not `//host`, which the editor does not link either.
function configureLinkify(linkify) {
  linkify.set({ fuzzyLink: false, fuzzyEmail: true });
  linkify.add("//", null);
  linkify.add("www.", {
    validate(text, pos, self) {
      const re = self.re.get_relative_proto_validator();
      re.lastIndex = pos;
      const m = re.exec(text);
      return m ? m[0].length : 0;
    },
    normalize(match) {
      match.url = "http://" + match.url;
    },
  });
}

function create({ nested }) {
  const md = new MarkdownIt({ html: true, linkify: true, typographer: false, breaks: false });
  configureLinkify(md.linkify);

  const renderNested = (text, env) => nestedMd().render(prepare(text).body, env);
  let nestedInstance = null;
  const nestedMd = () => (nestedInstance ||= create({ nested: true }));

  // markdown-it-multimd-table 4.2.3 targets markdown-it 12 and calls utils.assign (removed in 13+)
  md.utils.assign ||= Object.assign;

  md.use(commentsPlugin);
  md.use(interop(footnote));
  md.use(interop(mark));
  md.use(interop(multimdTable), { multiline: true, rowspan: true, headerless: true, multibody: false });
  md.use(interop(bracketedSpans));
  md.use(interop(katexPlugin), { throwOnError: false, strict: "ignore" });
  // `$ a 7 $`: an opening dollar followed by whitespace is a price, not a formula (docs/02)
  md.inline.ruler.before("math_inline", "note62_dollar_space", (state, silent) => {
    if (state.src.charCodeAt(state.pos) !== 0x24 || !/\s/.test(state.src[state.pos + 1] || "")) return false;
    if (!silent) state.push("text", "", 0).content = "$";
    state.pos += 1;
    return true;
  });
  // a literal `${toc}` inside a sentence must stay text and not open an inline formula
  md.inline.ruler.before("math_inline", "note62_toc_literal", (state, silent) => {
    if (!state.src.startsWith("${toc}", state.pos)) return false;
    if (!silent) state.push("text", "", 0).content = "${toc}";
    state.pos += 6;
    return true;
  });
  md.use(wikilinksPlugin, { renderNested, extractFragment: (text, fragment) => extractFragment(nestedMd(), text, fragment) });
  md.use(tagsPlugin);
  md.use(calloutsPlugin);
  md.use(fencesPlugin);
  md.use(badgePlugin); // before anchor: slugs must not contain the {.badge} text
  if (nested) {
    // Headings of a transcluded note get ids too, prefixed per embed (env.anchorPrefix) so they stay
    // unique in the document and never collide with a heading of the same name in the including note.
    md.core.ruler.push("note62_nested_anchors", (state) => {
      const prefix = (state.env && state.env.anchorPrefix) || "";
      const used = new Set();
      const t = state.tokens;
      for (let i = 0; i < t.length; i++) {
        if (t[i].type !== "heading_open" || !t[i + 1] || t[i + 1].type !== "inline") continue;
        const base = slugify(headingText(t[i + 1])) || "section";
        let slug = base;
        for (let n = 1; used.has(slug); n++) slug = `${base}-${n}`;
        used.add(slug);
        t[i].attrSet("id", prefix + slug);
      }
    });
  }
  if (!nested) {
    md.use(interop(anchor), { slugify, tabIndex: false, getTokensText: (children) => headingText({ children }) });
    md.use(interop(tocDoneRight), { placeholder: "\\$\\{toc\\}", slugify, level: 2, listType: "ul" });
    restrictTocToOwnLine(md);
  }
  md.use(tasksPlugin);
  md.use(viewsPlugin);
  md.use(blockIdPlugin);
  md.use(linksPlugin);
  md.use(dataLinePlugin);

  // display math keeps its source line, too
  const mathBlock = md.renderer.rules.math_block;
  if (mathBlock) {
    md.renderer.rules.math_block = (tokens, idx, o, e, s) => {
      const html = mathBlock(tokens, idx, o, e, s);
      const t = tokens[idx];
      return t.map && !(e && e.nested) ? html.replace("<p ", `<p data-line="${t.map[0]}" data-line-end="${t.map[1]}" `) : html;
    };
  }
  return md;
}

/** Text of a heading as the anchor plugin sees it (markdown-it-anchor / toc use text and code_inline children). */
function headingText(inline) {
  // A line break inside a heading (a setext heading of several lines) is a space, as in the outline of the editor.
  return (inline.children || [])
    .filter((t) => t.type === "text" || t.type === "code_inline" || t.type === "softbreak" || t.type === "hardbreak")
    .map((t) => (t.type === "softbreak" || t.type === "hardbreak" ? " " : t.content))
    .join("");
}

/**
 * Markdown of a heading section or of the block carrying `^id`, found on the parsed tokens: headings
 * are compared with the very text and `slugify` that generate the anchors (so `## Stav [hotovo]{.badge}`
 * is `stav-hotovo`), and headings or block ids inside code fences are never matched.
 */
export function extractFragment(md, text, fragment) {
  const body = prepare(text).body;
  const lines = body.split("\n");
  const tokens = md.parse(body, { labels: {}, nested: true });
  if (fragment.startsWith("^")) {
    const re = new RegExp("(^|\\s)\\^" + fragment.slice(1).replace(/[.*+?^${}()|[\]\\]/g, "\\$&") + "\\s*$");
    for (let i = 0; i < tokens.length; i++) {
      if (tokens[i].type !== "inline" || !re.test(tokens[i].content)) continue;
      const open = tokens[i - 1];
      const map = (open && open.map) || tokens[i].map;
      if (!map) return null;
      const out = lines.slice(map[0], map[1]);
      out[out.length - 1] = out[out.length - 1].replace(re, "");
      return out.join("\n").replace(/\s+$/, "");
    }
    return null;
  }
  const want = slugify(fragment);
  let start = -1;
  let level = 0;
  for (let i = 0; i < tokens.length; i++) {
    const t = tokens[i];
    if (t.type !== "heading_open" || !t.map) continue;
    const n = Number(t.tag.slice(1));
    if (start < 0) {
      if (slugify(headingText(tokens[i + 1])) === want) {
        start = t.map[0];
        level = n;
      }
    } else if (n <= level) {
      return lines.slice(start, t.map[0]).join("\n");
    }
  }
  return start < 0 ? null : lines.slice(start).join("\n");
}

/** toc-done-right accepts `${toc}` followed by text; docs/02 allows only a standalone line. */
function restrictTocToOwnLine(md) {
  const rules = md.block.ruler.__rules__;
  const idx = md.block.ruler.__find__("toc");
  if (idx < 0) return;
  const original = rules[idx].fn;
  md.block.ruler.at(
    "toc",
    (state, startLine, endLine, silent) => {
      const line = state.src.slice(state.bMarks[startLine] + state.tShift[startLine], state.eMarks[startLine]);
      if (line.trim() !== "${toc}") return false;
      return original(state, startLine, endLine, silent);
    },
    { alt: ["paragraph", "reference", "blockquote"] },
  );
}

/**
 * Strips a BOM and frontmatter while keeping line numbers: the frontmatter lines are replaced
 * by empty lines, so `data-line` still matches the editor.
 */
export function prepare(text) {
  let src = text.charCodeAt(0) === 0xfeff ? text.slice(1) : text;
  if (src.includes("\r")) src = src.replace(/\r\n?/g, "\n");
  const fm = frontmatterSpan(src);
  if (fm.lines === 0) return { body: src, frontmatter: null, frontmatterLines: 0 };
  return { body: "\n".repeat(fm.lines) + src.slice(fm.end), frontmatter: fm.inner, frontmatterLines: fm.lines };
}

/**
 * The frontmatter is not part of the preview: the properties of a note belong to the Properties tab of the
 * right panel (docs/09). The lines it takes are still skipped by `prepare`, so line numbers stay true.
 */
export function frontmatterHTML() {
  return "";
}

let shared = null;

/** Renders a note to (unsanitised) HTML. `env` is described in README of Web/ and in docs/04. */
export function renderMarkdown(text, env = {}) {
  shared ||= create({ nested: false });
  const { body, frontmatter } = prepare(text);
  // embedSeq numbers the transclusions of this render: their ids get a unique prefix
  const html = shared.render(body, { ...env, embedSeq: { n: 0 } });
  return (frontmatter !== null ? frontmatterHTML(frontmatter, env.labels) : "") + html;
}

/** The shared markdown-it instance of the top-level document (also used by the block renderer). */
export function markdown() {
  shared ||= create({ nested: false });
  return shared;
}

/**
 * Parses `body` (already prepared, see `prepare`) into tokens. With `fromLine` the text is a slice of a
 * longer document that starts at that source line: empty lines stand in for the lines before it, so every
 * `map` and `data-line` is absolute and no number needs fixing afterwards.
 */
export function parseBody(body, env, fromLine = 0) {
  const src = fromLine > 0 ? "\n".repeat(fromLine) + body : body;
  return markdown().parse(src, env);
}

/** HTML of a run of tokens (a block, or the whole document). */
export function renderTokens(tokens, env) {
  const md = markdown();
  return md.renderer.render(tokens, md.options, env);
}

export { create as createMarkdown };
