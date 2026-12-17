// Splitting a parsed document into top-level blocks for incremental rendering (preview-doc.js).
//
// A block is a run of markdown-it tokens from one level-0 opening token to its closing token (or a
// single level-0 token such as a fence). Rendering the blocks one by one and concatenating the HTML
// gives the same markup as rendering the whole token stream, with one exception that is checked here:
// raw HTML typed by the user may leave a tag open at the end of a block, and the browser would then
// nest the following blocks inside it. Such a block is not "separable" and the document falls back
// to rendering as one piece.

const VOID = new Set(["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"]);

// elements with their own parsing rules (raw text, tables, foreign content, forms ...): never trusted to be local
const SPECIAL = new Set([
  "script", "style", "textarea", "title", "xmp", "iframe", "noembed", "noframes", "noscript", "plaintext", "svg", "math", "table", "thead",
  "tbody", "tfoot", "tr", "td", "th", "caption", "colgroup", "select", "option", "optgroup", "template", "frameset", "frame", "html",
  "head", "body", "form",
]);

const TAG = /<(\/?)([A-Za-z][A-Za-z0-9-]*)((?:"[^"]*"|'[^']*'|[^'">])*)>/g;

/**
 * True when the raw HTML of a block is self-contained: every tag it opens it also closes, strictly
 * nested, no element that changes the parsing rules, and no `data-line` attribute (the renderer owns
 * that one, a forged one must not be shifted along with the real ones).
 */
export function rawHtmlSafe(chunks) {
  if (!chunks || chunks.length === 0) return true;
  const text = chunks.join("\n");
  if (/data-line/i.test(text)) return false;
  const stack = [];
  const withoutComments = text.replace(/<!--[\s\S]*?-->/g, "");
  const rest = withoutComments.replace(TAG, (_m, close, name) => {
    const tag = name.toLowerCase();
    if (SPECIAL.has(tag)) stack.push("!");
    else if (close) {
      if (stack.pop() !== tag) stack.push("!");
    } else if (!VOID.has(tag)) stack.push(tag);
    return "";
  });
  // `<!doctype`, `<?php`, an unfinished comment or tag
  if (/<[A-Za-z/!?]/.test(rest)) return false;
  return stack.length === 0;
}

/**
 * Top-level blocks of a token stream: [{from, to, start, end, mapped, type, heading, toc, raw}].
 * `start`/`end` are the source lines (end exclusive); `heading` is set when the block contains a
 * heading at any depth, `toc` for a table of contents placeholder, `raw` lists the user HTML chunks.
 */
export function groupBlocks(tokens) {
  const groups = [];
  const n = tokens.length;
  let i = 0;
  while (i < n) {
    const first = tokens[i];
    const g = {
      from: i,
      to: i + 1,
      start: first.map ? first.map[0] : -1,
      end: first.map ? first.map[1] : -1,
      mapped: !!first.map,
      type: first.type,
      heading: false,
      toc: false,
      raw: [],
    };
    let depth = 0;
    let j = i;
    for (; j < n; j++) {
      const t = tokens[j];
      depth += t.nesting;
      if (t.type === "heading_open") g.heading = true;
      else if (t.type === "tocOpen") g.toc = true;
      else if (t.type === "html_block") g.raw.push(t.content);
      else if (t.type === "inline" && t.children) {
        for (const c of t.children) if (c.type === "html_inline" && !(c.meta && c.meta.generated)) g.raw.push(c.content);
      }
      if (depth <= 0) break;
    }
    g.to = Math.min(j + 1, n);
    // the pokyn comment above a table (docs/22) belongs to the table: a change of either re-renders both
    const prev = groups[groups.length - 1];
    if (
      prev && prev.type === "html_block" && g.type === "table_open" && prev.mapped && g.mapped && prev.end === g.start &&
      /^<!--\s+table(\s|$)/i.test(prev.raw[0] || "")
    ) {
      prev.to = g.to;
      prev.end = g.end;
      prev.raw.push(...g.raw);
    } else groups.push(g);
    i = g.to;
  }
  return groups;
}

/**
 * Can the document be kept as separately rendered blocks? Every block must be mapped to source lines
 * (except the footnote list that the footnote plugin appends at the end) and its raw HTML self-contained.
 */
export function separable(groups) {
  let tail = null;
  for (let k = 0; k < groups.length; k++) {
    const g = groups[k];
    if (!g.mapped) {
      if (g.type === "footnote_block_open" && k === groups.length - 1) {
        tail = g;
        continue;
      }
      return { ok: false, tail: null };
    }
    if (!rawHtmlSafe(g.raw)) return { ok: false, tail: null };
  }
  return { ok: true, tail };
}
