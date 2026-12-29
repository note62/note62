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
import lineMarksPlugin from "./plugins/linemarks.js";
import srcPosPlugin, { replaceContent } from "./plugins/srcpos.js";
import wikilinksPlugin from "./plugins/wikilinks.js";
import calloutsPlugin from "./plugins/callouts.js";
import tasksPlugin from "./plugins/tasks.js";
import viewsPlugin from "./plugins/views.js";
import tableWidthsPlugin from "./plugins/tablewidths.js";
import tableTypesPlugin from "./plugins/tabletypes.js";
import directionPlugin from "./plugins/direction.js";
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

function create({ nested, srcPos = false }) {
  const md = new MarkdownIt({ html: true, linkify: true, typographer: false, breaks: false });
  configureLinkify(md.linkify);

  // A single line break is a <br> unless the host asks for strict CommonMark (`env.strictLineBreaks`, docs/02).
  // Decided per render from `env`, so one instance serves both modes and nested (embedded) notes inherit it.
  md.renderer.rules.softbreak = (tokens, idx, options, env) => (env && env.strictLineBreaks ? "\n" : "<br>\n");

  const renderNested = (text, env) => nestedMd().render(prepare(text).body, env);
  let nestedInstance = null;
  const nestedMd = () => (nestedInstance ||= create({ nested: true }));

  // markdown-it-multimd-table 4.2.3 targets markdown-it 12 and calls utils.assign (removed in 13+)
  md.utils.assign ||= Object.assign;

  md.use(commentsPlugin);
  md.use(lineMarksPlugin);
  md.use(interop(footnote));
  md.use(interop(mark));
  md.use(interop(multimdTable), { multiline: true, rowspan: true, headerless: true, multibody: false });
  md.use(tableWidthsPlugin);
  md.use(tableTypesPlugin);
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
    recordHeading(md); // after anchor (the id stays `record`), before the table of contents reads the text
    const toc = tocHeadings(md);
    md.use(interop(tocDoneRight), { placeholder: "\\$\\{toc\\}", level: TOC_LEVEL, listType: "ul", ...toc.options });
    toc.attach();
    restrictTocToOwnLine(md);
  }
  md.use(tasksPlugin);
  md.use(viewsPlugin);
  md.use(blockIdPlugin);
  md.use(linksPlugin);
  md.use(dataLinePlugin);
  md.use(directionPlugin);
  // the last plugin: it wraps the rules of all the others. Only the instance that works out the positions of the source has it (a click that goes to the editor): its wrappers cost the parser time at every render
  if (srcPos) md.use(srcPosPlugin);

  alignMathBlock(md);
  alignReference(md);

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

/** Whether the frontmatter (without its fences) has the key `habit`, at its top level. */
export function isHabit(frontmatter) {
  return frontmatter !== null && /^(habit|"habit"|'habit')[ \t]*:([ \t].*)?$/m.test(frontmatter);
}

/**
 * The heading `!record` of a habit (docs/07) is shown as a word of the language of the app. Only what is shown
 * changes: the ids, and so the links to the heading, are made from the text of the note.
 */
function recordHeading(md) {
  md.core.ruler.push("note62_record_heading", (state) => {
    if (!state.env || !state.env.habit) return;
    const t = state.tokens;
    for (let i = 0; i + 1 < t.length; i++) {
      if (t[i].type !== "heading_open" || t[i + 1].type !== "inline") continue;
      const [text, ...rest] = (t[i + 1].children || []).filter((c) => c.type !== "text" || c.content !== "");
      if (rest.length || !text || text.type !== "text" || text.content.trim().toLowerCase() !== "!record") continue;
      replaceContent(text, (state.env.labels && state.env.labels.habitRecord) || "Log");
    }
  });
}

const TOC_LEVEL = 2;

/**
 * The table of contents links to the headings by the ids that markdown-it-anchor gave them and shows the text
 * `headingText` reads (a setext heading of several lines is `a b`, not `ab`): the plugin builds both from its
 * own reading of the heading, which differs, so its slug and text are replaced by those of the heading itself
 * (the n-th link of the table is the n-th heading of level `TOC_LEVEL` or more).
 */
function tocHeadings(md) {
  const headings = [];
  let cursor = 0;
  return {
    options: {
      slugify: (text) => (headings[cursor] ? headings[cursor].id : slugify(text)),
      format: (text, escape) => escape(headings[cursor] ? headings[cursor++].text : text),
    },
    attach() {
      md.core.ruler.push("note62_toc_headings", (state) => {
        headings.length = 0;
        const t = state.tokens;
        for (let i = 0; i < t.length; i++) {
          if (t[i].type !== "heading_open" || !t[i + 1] || t[i + 1].type !== "inline") continue;
          if (Number(t[i].tag.slice(1)) < TOC_LEVEL) continue;
          headings.push({ id: t[i].attrGet("id") || "", text: headingText(t[i + 1]) });
        }
      });
      const body = md.renderer.rules.tocBody;
      md.renderer.rules.tocBody = (...args) => {
        cursor = 0;
        return body(...args);
      };
    },
  };
}

/**
 * Display math as the editor reads it (docs/02): a line that starts with `$$` (not `$$$`) opens a block, a line
 * with another `$$` closes it, `$$x$$` alone on a line is a block and `$$x$$ text` is not. A block that is not
 * closed before the end of its container is not a block, so its lines stay text (`@vscode/markdown-it-katex` would
 * run it to the end of the note).
 */
function alignMathBlock(md) {
  md.block.ruler.at(
    "math_block",
    (state, start, end, silent) => {
      const first = state.src.slice(state.bMarks[start] + state.tShift[start], state.eMarks[start]);
      if (!first.startsWith("$$") || first.startsWith("$$$")) return false;
      const rest = first.slice(2);
      const closes = [...rest.matchAll(/\$\$/g)];
      if (closes.length > 1) return false;
      let firstLine = rest;
      let lastLine = "";
      let next = start;
      if (closes.length === 1) {
        if (rest.slice(closes[0].index + 2).trim() !== "") return false;
        firstLine = rest.trim().slice(0, -2);
      } else {
        let closed = false;
        // The closing `$$` has to lie in the container of the line that opens the block. A line that is only a
        // lazy continuation of a list item (`- $$` and then `$$` at the left margin) belongs to the container
        // outside the item, where the block is read again from this line on (and is closed by its own `$$`).
        const container = Math.min(state.blkIndent, state.sCount[start]);
        for (next = start + 1; next < end; next++) {
          const from = state.bMarks[next] + state.tShift[next];
          const to = state.eMarks[next];
          if (from < to && state.sCount[next] < container) break;
          const at = state.src.slice(from, to).indexOf("$$");
          if (at >= 0) {
            lastLine = state.src.slice(from, from + at);
            closed = true;
            break;
          }
        }
        if (!closed) return false;
      }
      if (silent) return true;
      state.line = next + 1;
      const token = state.push("math_block", "math", 0);
      token.block = true;
      token.content =
        (firstLine.trim() ? firstLine + "\n" : "") +
        state.getLines(start + 1, next, state.tShift[start], true) +
        (lastLine.trim() ? lastLine : "");
      token.map = [start, state.line];
      token.markup = "$$";
      return true;
    },
    { alt: ["paragraph", "reference", "blockquote", "list"] },
  );
}

/**
 * What Note62 reads differently from a definition (docs/02), as the editor does: `[Source]: [[Note]]` and
 * `[Source]: ![[image.png]]` keep their wikilink and embed, in a list item `- [x]: done` is a task state with a
 * text and not the label `x`, and a line with a comment `%%` is no definition.
 */
function alignReference(md) {
  const rules = md.block.ruler.__rules__;
  const idx = md.block.ruler.__find__("reference");
  if (idx < 0) return;
  const original = rules[idx].fn;
  md.block.ruler.at(
    "reference",
    (state, start, end, silent) => {
      const line = state.src.slice(state.bMarks[start] + state.tShift[start], state.eMarks[start]);
      if (/^\[[^\]]*\]:[ \t]*(?:\[\[\S\S|!\[\[\S\S\S)/.test(line) || line.includes("%%")) return false;
      const previous = state.tokens[state.tokens.length - 1];
      const startsItem = previous && previous.type === "list_item_open" && previous.map && previous.map[0] === start;
      if (startsItem && /^\[[ @xX-]\]:/.test(line)) return false;
      return original(state, start, end, silent);
    },
    { alt: [] },
  );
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
let positioned = null;

/** Renders a note to (unsanitised) HTML. `env` is described in README of Web/ and in docs/04; `env.srcPos` (with `lineMarks`) adds the positions in the source. */
export function renderMarkdown(text, env = {}) {
  const md = env.srcPos ? (positioned ||= create({ nested: false, srcPos: true })) : (shared ||= create({ nested: false }));
  const { body, frontmatter } = prepare(text);
  // embedSeq numbers the transclusions of this render: their ids get a unique prefix
  const html = md.render(body, { ...env, habit: isHabit(frontmatter), embedSeq: { n: 0 } });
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
