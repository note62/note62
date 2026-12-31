// `[[wikilinks]]` and `![[embeds]]` (docs/02, docs/04).
// The Swift side resolves targets: env.links maps the target text as written (trimmed,
// without #fragment and |alias, in NFC) to a vault-relative path, or to {path, ambiguous: true}.
// JS never searches the vault. Transclusion needs the text of the target note in env.notes
// and its own link map in env.noteLinks[path] (resolution depends on the source note); depth is limited to 3 and cycles stop.

import { spAttr } from "./srcpos.js";
import { extensionOf, isImagePath, own, parseWikilink, slugify, vaultURL } from "../util.js";

export const MAX_TRANSCLUSION_DEPTH = 3;
/** The path suffix the host gives a CSV file for the page (`VaultKit.CSVFile.embedSuffix`): its text is a Markdown table. */
export const CSV_EMBED_SUFFIX = ".n62csv.md";

const esc = (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

/** Whether `path` names a CSV file (the extension `.csv` after a name). */
function isCSVPath(path) {
  return /.\.csv$/i.test(String(path).split("/").pop());
}

/** The `<!-- table` comment right above (no blank line between) the paragraph at `i`, as its text, or null. */
function directiveAbove(t, i) {
  const prev = t[i - 1];
  if (!prev || prev.type !== "html_block" || !prev.map || !t[i].map || prev.map[1] !== t[i].map[0]) return null;
  const text = prev.content.trim();
  return /^<!--\s+table(\s|$)/i.test(text) && text.endsWith("-->") ? text : null;
}

/**
 * The instructions of a CSV file are the comment at the start of its text (`<!-- table … -->`). The comment of the
 * note above the embed replaces its column lines whole; `decimal: ,` is the one of the note, and the one of the file
 * when the note has none (docs/22 "Pokyny v souboru CSV").
 */
function mergeDirectives(directive, text) {
  const m = /^(<!-- table[^\n]*)\n[\s\S]*?\n-->\n/.exec(text);
  if (!m) return `${directive}\n${text}`;
  const comma = (line) => /^<!--\s+table(?:\s.*)?\sdecimal:\s*,(?:\s|$)/i.test(`${line} `);
  const lines = directive.split("\n");
  if (!comma(lines[0]) && comma(m[1])) lines[0] = `${lines[0].trimEnd()} decimal: ,`;
  return `${lines.join("\n")}\n${text.slice(m[0].length)}`;
}

/** An embedded CSV file is a table: a block, and it takes the directives of the comment above it. */
function csvBlock(t, i, kid) {
  const directive = directiveAbove(t, i);
  if (directive) kid.meta = { ...(kid.meta || {}), n62Directive: directive };
  t[i].tag = "div";
  t[i + 2].tag = "div";
  t[i].attrJoin("class", "embed-block");
}

export function lookupLink(env, target) {
  const links = env && env.links;
  if (!links || !target) return null;
  // the keys are NFC (PreviewEnvironment); a name typed decomposed is the same name (docs/02)
  const name = target.normalize("NFC");
  let v = own(links, name);
  if (v === undefined) v = own(links, name.toLowerCase());
  if (v === undefined) return null;
  if (typeof v === "string") return { path: v, ambiguous: false };
  return v && typeof v.path === "string" ? { path: v.path, ambiguous: !!v.ambiguous } : null;
}

function wikilinkRule(state, silent) {
  const src = state.src;
  const pos = state.pos;
  const isEmbed = src.charCodeAt(pos) === 0x21; // !
  const open = isEmbed ? pos + 1 : pos;
  if (src.charCodeAt(open) !== 0x5b || src.charCodeAt(open + 1) !== 0x5b) return false;
  const start = open + 2;
  let end = -1;
  for (let i = start; i < state.posMax - 1; i++) {
    const c = src.charCodeAt(i);
    if (c === 0x0a) return false;
    if (c === 0x5b && src.charCodeAt(i + 1) === 0x5b) return false;
    if (c === 0x5d && src.charCodeAt(i + 1) === 0x5d) {
      end = i;
      break;
    }
  }
  if (end < 0) return false;
  const raw = src.slice(start, end);
  const parsed = parseWikilink(raw);
  if (!parsed.target && !parsed.fragment && !parsed.alias) return false; // `[[]]`
  if (!silent) {
    const token = state.push(isEmbed ? "note62_embed" : "note62_wikilink", "", 0);
    token.meta = { ...parsed, raw };
    token.content = raw;
  }
  state.pos = end + 2;
  return true;
}

export function displayText(m) {
  if (m.alias) return m.alias;
  let t = m.target;
  if (m.fragment) t += (t ? " > " : "") + m.fragment.replace(/^\^/, "");
  return t;
}

export default function wikilinksPlugin(md, options = {}) {
  const { renderNested, extractFragment } = options;

  md.inline.ruler.before("image", "note62_embed", wikilinkRule);
  md.inline.ruler.before("link", "note62_wikilink", wikilinkRule);

  md.renderer.rules.note62_wikilink = (tokens, idx, _opts, env) => {
    const m = tokens[idx].meta;
    const sp = spAttr(tokens[idx]);
    const text = esc(displayText(m));
    if (!m.target) {
      // [[#Heading]] / [[#^block]] in the same note, or alias-only link without target
      if (!m.fragment) {
        return `<a class="wikilink unresolved"${sp} data-target="">${text}</a>`;
      }
      const id = ((env && env.anchorPrefix) || "") + (m.fragment.startsWith("^") ? "block-" + m.fragment.slice(1) : slugify(m.fragment));
      return `<a class="wikilink self"${sp} href="#${esc(id)}" data-fragment="${esc(m.fragment)}">${text}</a>`;
    }
    const hit = lookupLink(env, m.target);
    if (!hit) {
      return `<a class="wikilink unresolved"${sp} data-target="${esc(m.target)}" data-fragment="${esc(m.fragment)}">${text}</a>`;
    }
    const cls = "wikilink" + (hit.ambiguous ? " ambiguous" : "");
    return `<a class="${cls}"${sp} href="${esc(vaultURL(hit.path))}" data-target="${esc(m.target)}" data-path="${esc(hit.path)}" data-fragment="${esc(m.fragment)}">${text}</a>`;
  };

  md.renderer.rules.note62_embed = (tokens, idx, _opts, env) => {
    const m = tokens[idx].meta;
    const unresolved = `<span class="wikilink unresolved embed" data-target="${esc(m.target)}">![[${esc(m.raw)}]]</span>`;
    const hit = lookupLink(env, m.target);
    if (!hit) return unresolved;
    const ext = extensionOf(hit.path);
    const url = vaultURL(hit.path);

    if (isImagePath(hit.path)) {
      const width = /^\d+$/.test(m.alias || "") ? ` width="${m.alias}"` : "";
      const alt = m.alias && !width ? m.alias : m.target;
      return `<img class="embed" src="${esc(url)}" alt="${esc(alt)}" data-path="${esc(hit.path)}"${width}>`;
    }
    if (ext === "pdf") {
      const page = /^page=(\d+)$/.exec(m.fragment);
      return `<div class="embed-pdf" data-src="${esc(url)}" data-page="${page ? page[1] : ""}" data-path="${esc(hit.path)}"><a class="embed-file" href="${esc(url)}" data-path="${esc(hit.path)}">${esc(m.target)}</a></div>`;
    }
    if (ext === "md" || ext === "") {
      return renderTransclusion(hit.path, m, env, unresolved, tokens[idx].meta.n62Directive || null);
    }
    return `<a class="embed-file" href="${esc(url)}" data-path="${esc(hit.path)}">${esc(m.alias || m.target)}</a>`;
  };

  // `![](data/sales.csv)` is the same as `![[data/sales.csv]]`; the text of the file is under its path of the page
  const image = md.renderer.rules.image || ((tokens, i, options, env, self) => self.renderToken(tokens, i, options));
  md.renderer.rules.image = (tokens, idx, options, env, self) => {
    const path = tokens[idx].attrGet("data-path");
    if (!path || !isCSVPath(path)) return image(tokens, idx, options, env, self);
    const missing = `<span class="wikilink unresolved embed" data-target="${esc(path)}">![](${esc(path)})</span>`;
    const directive = (tokens[idx].meta || {}).n62Directive || null;
    // the host names the file as the vault stores it (the path may be written in another case)
    const hit = lookupLink(env, path);
    const key = hit && hit.path.endsWith(CSV_EMBED_SUFFIX) ? hit.path : path + CSV_EMBED_SUFFIX;
    return renderTransclusion(key, { target: path, fragment: "" }, env, missing, directive);
  };

  function renderTransclusion(path, m, env, unresolved, directive = null) {
    const depth = env.depth || 0;
    const stack = env.stack || [];
    const label = own(env.labels, "transclusionLimit") || "Embedded note limit reached";
    if (depth >= MAX_TRANSCLUSION_DEPTH || stack.includes(path) || path === env.notePath) {
      return `<div class="transclusion limit" data-path="${esc(path)}"><em>${esc(label)}: ${esc(m.target)}</em></div>`;
    }
    let text = own(env.notes, path);
    if (typeof text !== "string" || !renderNested) return unresolved;
    if (m.fragment && !/^page=/.test(m.fragment)) {
      const part = extractFragment ? extractFragment(text, m.fragment) : null;
      if (part === null) return unresolved;
      text = part;
    }
    // an embedded CSV file: the comment above the embed holds the directives of its table (docs/22)
    const csv = path.endsWith(CSV_EMBED_SUFFIX);
    if (csv && directive) text = mergeDirectives(directive, text);
    // ids inside this embed are unique in the whole document: embed-<n>-…
    const seq = env.embedSeq || (env.embedSeq = { n: 0 });
    const anchorPrefix = `embed-${++seq.n}-`;
    const html = renderNested(text, {
      ...env,
      anchorPrefix,
      docId: anchorPrefix.slice(0, -1), // footnote ids (markdown-it-footnote) are scoped by it

      notePath: path,
      // links of a transcluded note are resolved relative to *that* note, not to the including one
      links: own(env.noteLinks, path) || {},
      depth: depth + 1,
      stack: [...stack, env.notePath || ""],
      nested: true,
      csv,
    });
    const cls = csv ? "transclusion csv-embed" : "transclusion";
    return `<div class="${cls}" data-path="${esc(path)}" data-title="${esc(m.target)}">${html}</div>`;
  }

  // A paragraph that consists only of a block-like embed must not be a <p> (<div> inside <p>).
  md.core.ruler.push("note62_embed_block", (state) => {
    const t = state.tokens;
    for (let i = 0; i + 2 < t.length; i++) {
      if (t[i].type !== "paragraph_open" || t[i + 1].type !== "inline" || t[i + 2].type !== "paragraph_close") continue;
      const kids = (t[i + 1].children || []).filter((c) => !(c.type === "softbreak" || (c.type === "text" && c.content.trim() === "")));
      if (kids.length === 1 && kids[0].type === "image" && isCSVPath(kids[0].attrGet("src") || "")) {
        csvBlock(t, i, kids[0]);
        continue;
      }
      if (kids.length !== 1 || kids[0].type !== "note62_embed") continue;
      const m = kids[0].meta;
      if (isCSVPath(m.target)) {
        csvBlock(t, i, kids[0]);
        continue;
      }
      const looksInline = isImagePath(m.target);
      if (looksInline) continue;
      t[i].tag = "div";
      t[i + 2].tag = "div";
      t[i].attrJoin("class", "embed-block");
    }
  });
}
