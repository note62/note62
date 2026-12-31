// Block-level glue: data-line, block IDs (`^id`), fenced blocks (diagrams, tasks, views), link and
// image rewriting, badge colours, tags.

import { hashString, own, resolveRelative, vaultURL } from "../util.js";
import { tokenRegExp } from "../task-grammar.js";
import { cutToken, spAttr } from "./srcpos.js";

const BLOCK_ID = tokenRegExp("blockId");
const TAG = tokenRegExp("tag", "");

const esc = (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");

/** Info string -> diagram kind (`dot` and `graphviz` are the same engine). */
const DIAGRAM_KINDS = { mermaid: "mermaid", plantuml: "plantuml", dot: "graphviz", graphviz: "graphviz", markmap: "markmap" };

const BADGE_COLORS = ["gray", "blue", "green", "yellow", "orange", "red", "purple"];

export function dataLinePlugin(md) {
  md.core.ruler.push("note62_data_line", (state) => {
    if (state.env && state.env.nested) return; // transcluded notes have their own line numbers
    for (const tok of state.tokens) {
      if (!tok.map || !tok.block || tok.nesting < 0 || tok.type === "inline" || tok.type === "html_block") continue;
      if (tok.type === "note62_callout_title_open") continue;
      tok.attrSet("data-line", String(tok.map[0]));
      tok.attrSet("data-line-end", String(tok.map[1]));
    }
  });
}

/** `paragraph text ^id` -> id="block-id" on the paragraph (or list item), the marker is removed. */
export function blockIdPlugin(md) {
  md.core.ruler.push("note62_block_id", (state) => {
    const t = state.tokens;
    const prefix = (state.env && state.env.anchorPrefix) || "";
    for (let i = 0; i < t.length; i++) {
      if (t[i].type !== "inline" || !t[i].children || !t[i].children.length) continue;
      const kids = t[i].children;
      const last = kids[kids.length - 1];
      if (last.type !== "text") continue;
      const m = BLOCK_ID.exec(last.content);
      if (!m) continue;
      last.content = last.content.slice(0, m.index).replace(/\s+$/, "");
      cutToken(last, 0, last.content.length);
      const owner = t[i - 1];
      if (owner && owner.type === "paragraph_open") {
        if (owner.hidden) {
          for (let k = i - 1; k >= 0; k--) {
            if (t[k].type === "list_item_open") {
              t[k].attrSet("id", prefix + "block-" + m[1]);
              break;
            }
          }
        } else {
          owner.attrSet("id", prefix + "block-" + m[1]);
        }
      }
    }
  });
}

// `!include` lines of a PlantUML diagram. The engine has neither a file system nor a network, so Swift answers
// them (env.diagramIncludes, by the note path, then the block and the trimmed line, see `includeKey`): the line is
// replaced by the text of the file, nested includes already expanded. An answer belongs to its block, because the
// same line can be a comment (or part of a procedure that is never called) in one block and a real include in another. Same line shape as PlantUMLIncludeDirective in PreviewKit.
const INCLUDE_LINE = /^\s*!include(?:url|_once|_many|sub)?[ \t]+\S/;

/** The key of an answer: the block without leading white space and trailing empty lines, a NUL, the line (Swift: `answerKey`). */
export function includeKey(src, line) {
  const lines = src.replace(/\r/g, "").split("\n");
  while (lines.length && /^[ \t]*$/.test(lines[lines.length - 1])) lines.pop();
  return lines.map((l) => l.replace(/^[ \t]+/, "")).join("\n") + "\0" + line.trim();
}

/** `{ src }` with the includes expanded, `{ error }` with Swift's message, `{ pending }` while Swift has not answered. */
export function expandIncludes(src, includes) {
  if (!src.includes("!include")) return { src };
  const lines = src.split("\n");
  for (let i = 0; i < lines.length; i++) {
    if (!INCLUDE_LINE.test(lines[i])) continue;
    const entry = includes && typeof includes === "object" ? own(includes, includeKey(src, lines[i])) : undefined;
    if (!entry || typeof entry !== "object") return { pending: true };
    if (typeof entry.error === "string") return { error: entry.error };
    if (typeof entry.text !== "string") return { pending: true };
    lines[i] = entry.text;
  }
  return { src: lines.join("\n") };
}

export function fencesPlugin(md) {
  md.renderer.rules.fence = (tokens, idx, _opts, env, self) => {
    const tok = tokens[idx];
    const lang = tok.info.trim().split(/\s+/)[0].toLowerCase();
    const line = tok.attrGet("data-line");
    const lineAttr = line === null ? "" : ` data-line="${line}" data-line-end="${tok.attrGet("data-line-end")}"`;
    const kind = own(DIAGRAM_KINDS, lang);
    if (kind) {
      let src = tok.content;
      // a map's links resolve against the note it is in, so the note is part of what the picture depends on
      const noteKey = kind === "markmap" ? ((env && env.notePath) || "") + "\n" : undefined;
      const noteAttr = noteKey === undefined ? "" : ` data-note="${esc(noteKey.slice(0, -1))}"`;
      const hashOf = (text) => ` data-hash="${hashString(kind + "\n" + (noteKey ?? "") + text)}"`;
      let hash = hashOf(src);
      if (kind === "plantuml") {
        // the answers are by the file the text comes from: the same line includes another file in another folder
        const expanded = expandIncludes(src, own(env && env.diagramIncludes, (env && env.notePath) || ""));
        if (expanded.error !== undefined) {
          const title = esc(own(env && env.labels, "diagramError") || "Diagram error");
          return (
            `<div class="diagram has-error" data-kind="${kind}"${lineAttr}><div class="diagram-body">` +
            `<div class="diagram-error"><strong>${title}</strong><pre>${esc(expanded.error)}</pre></div></div></div>\n`
          );
        }
        // without data-hash the placeholder is never rendered: it waits until Swift has answered
        if (expanded.pending) hash = "";
        else {
          src = expanded.src;
          hash = hashOf(src);
        }
      }
      return (
        `<div class="diagram" data-kind="${kind}"${hash}${noteAttr}${lineAttr}>` +
        `<div class="diagram-body"><pre class="diagram-pending"><code>${esc(src)}</code></pre></div></div>\n`
      );
    }
    if (lang === "tasks") return md.renderer.rules.note62_tasks_block(tokens, idx, _opts, env, self);
    if (lang === "view") return md.renderer.rules.note62_view_block(tokens, idx, _opts, env, self);
    const cls = lang ? ` class="language-${esc(lang)}"` : "";
    // `data-fence`: the block starts with its fence line (an indented code block does not), see `selection.js`
    return `<pre${lineAttr} data-fence><code${cls}>${esc(tok.content)}</code></pre>\n`;
  };
}

/** Relative links and images are rewritten to the vault scheme; external ones are marked. */
export function linksPlugin(md) {
  md.core.ruler.push("note62_links", (state) => {
    const notePath = state.env && state.env.notePath;
    const walk = (tokens) => {
      for (const tok of tokens) {
        if (tok.children) walk(tok.children);
        if (tok.type === "link_open") {
          const href = tok.attrGet("href") || "";
          if (/^[a-z][a-z0-9+.-]*:/i.test(href)) {
            tok.attrSet("class", "external");
            tok.attrSet("data-external", "1");
          } else if (href.startsWith("#") && href.length > 1) {
            // `[x](#sekce)` inside a transcluded note points to that note's own (prefixed) heading
            tok.attrSet("href", "#" + ((state.env && state.env.anchorPrefix) || "") + anchorNFC(href.slice(1)));
          } else if (!href.startsWith("#") && href !== "") {
            const [p, frag] = splitFragment(href);
            const path = resolveRelative(notePath, p);
            if (path === null) {
              tok.attrSet("class", "md-link outside");
              tok.attrSet("href", "#");
            } else {
              tok.attrSet("class", "md-link");
              tok.attrSet("data-path", path);
              if (frag) tok.attrSet("data-fragment", safeDecode(frag));
              tok.attrSet("href", vaultURL(path));
            }
          }
        } else if (tok.type === "image") {
          const src = tok.attrGet("src") || "";
          if (!/^[a-z][a-z0-9+.-]*:/i.test(src)) {
            const path = resolveRelative(notePath, src);
            if (path !== null) {
              tok.attrSet("src", vaultURL(path));
              tok.attrSet("data-path", path);
            } else {
              tok.attrSet("src", "");
            }
          }
        }
      }
    };
    walk(state.tokens);
  });
}

function splitFragment(href) {
  const i = href.indexOf("#");
  return i < 0 ? [href, ""] : [href.slice(0, i), href.slice(i + 1)];
}

/** The ids of headings are NFC (`slugify`); an anchor written decomposed leads to the same heading. */
function anchorNFC(anchor) {
  const id = safeDecode(anchor);
  const name = id.normalize("NFC");
  return name === id ? anchor : encodeURIComponent(name);
}

function safeDecode(s) {
  try {
    return decodeURIComponent(s);
  } catch {
    return s;
  }
}

/**
 * `[text]{.badge .green}`: markdown-it-bracketed-spans builds the span, the `{.class}` list after it
 * is applied here. markdown-it-attrs is deliberately not used: its table patterns break
 * markdown-it-multimd-table colspan rows (see docs/adr/0002-nahled.md). Only classes are supported.
 * Only spans with `.badge` count as badges, the first valid colour wins, default gray.
 */
export function badgePlugin(md) {
  md.core.ruler.push("note62_span_attrs", (state) => {
    for (const block of state.tokens) {
      const kids = block.children;
      if (!kids) continue;
      const stack = [];
      for (let i = 0; i < kids.length; i++) {
        const tok = kids[i];
        if (tok.type === "span_open") stack.push(tok);
        else if (tok.type === "span_close") {
          const open = stack.pop();
          const next = kids[i + 1];
          if (!open || !next || next.type !== "text") continue;
          const m = /^\{((?:\s*\.[\w-]+)+)\s*\}/.exec(next.content);
          if (!m) continue;
          const classes = m[1].split(".").map((c) => c.trim()).filter(Boolean);
          const written = next.content.length;
          next.content = next.content.slice(m[0].length);
          cutToken(next, m[0].length, written);
          if (classes.includes("badge")) {
            const color = classes.find((c) => BADGE_COLORS.includes(c)) || "gray";
            open.attrSet("class", `badge badge-${color}`);
          } else {
            // The classes of callouts belong to callouts: a span never passes for one (or for its title).
            const own = classes.filter((c) => !/^callout(?:-|$)/.test(c));
            if (own.length) open.attrSet("class", own.join(" "));
          }
        }
      }
    }
  });
}

/** `#tag` and `#area/sub` (docs/02): starts with a letter, not a hex colour, not part of a word/URL. */
export function tagsPlugin(md) {
  const isHexColor = (s) => /^(?:[0-9a-f]{3,4}|[0-9a-f]{6}|[0-9a-f]{8})$/i.test(s) && /\d/.test(s);
  md.inline.ruler.before("emphasis", "note62_tag", (state, silent) => {
    const src = state.src;
    const pos = state.pos;
    if (src.charCodeAt(pos) !== 0x23) return false;
    // same boundaries as every other token: shared with Swift via task-grammar.json
    const sticky = new RegExp(TAG.source, TAG.flags + "y");
    sticky.lastIndex = pos;
    const m = sticky.exec(src.slice(0, state.posMax));
    if (!m) return false;
    const name = m[1].replace(/[/-]+$/, "");
    if (isHexColor(name)) return false;
    if (!silent) {
      const tok = state.push("note62_tag", "", 0);
      tok.content = name;
    }
    state.pos = pos + 1 + name.length;
    return true;
  });
  md.renderer.rules.note62_tag = (tokens, idx) => {
    const name = tokens[idx].content;
    return `<span class="tag" role="link" tabindex="0" data-tag="${esc(name.toLowerCase())}"${spAttr(tokens[idx])}>#${esc(name)}</span>`;
  };
}
