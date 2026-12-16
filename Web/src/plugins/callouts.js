import { own } from "../util.js";

// Callouts: `> [!type]+- Title` (docs/02). Runs right after block parsing so the title and
// the rest of the first paragraph are still parsed by the inline rule.

export const CALLOUT_TYPES = ["note", "info", "tip", "success", "question", "warning", "danger", "bug", "example", "quote"];

export const CALLOUT_ALIASES = {
  abstract: "info",
  summary: "info",
  tldr: "info",
  todo: "info",
  hint: "tip",
  check: "success",
  done: "success",
  help: "question",
  faq: "question",
  caution: "warning",
  attention: "warning",
  error: "danger",
  fail: "danger",
  failure: "danger",
  missing: "danger",
  cite: "quote",
};

/** Maps any written type to one of CALLOUT_TYPES; unknown types become `note`. */
export function resolveCalloutType(raw) {
  const t = raw.toLowerCase();
  if (CALLOUT_TYPES.includes(t)) return { type: t, known: true };
  const alias = own(CALLOUT_ALIASES, t);
  if (alias) return { type: alias, known: true };
  return { type: "note", known: false };
}

const HEAD = /^\[!([A-Za-z][\w-]*)\]([+-])?[ \t]*([^\n]*)(?:\n([\s\S]*))?$/;

const cap = (s) => s.charAt(0).toUpperCase() + s.slice(1);

export default function calloutsPlugin(md) {
  md.core.ruler.after("block", "note62_callout", (state) => {
    const t = state.tokens;
    const labels = (state.env && state.env.labels) || {};
    for (let i = 0; i < t.length; i++) {
      if (t[i].type !== "blockquote_open") continue;
      const p = t[i + 1];
      const inl = t[i + 2];
      if (!p || p.type !== "paragraph_open" || !inl || inl.type !== "inline") continue;
      const m = HEAD.exec(inl.content);
      if (!m) continue;

      const raw = m[1];
      const fold = m[2] || "";
      const { type, known } = resolveCalloutType(raw);
      const rest = m[4] === undefined ? "" : m[4];
      let title = m[3].trim();
      if (!title) title = known ? own(labels, "callout." + type) || cap(type) : cap(raw);

      // matching blockquote_close
      let depth = 0;
      let close = -1;
      for (let j = i; j < t.length; j++) {
        if (t[j].type === "blockquote_open") depth++;
        else if (t[j].type === "blockquote_close" && --depth === 0) {
          close = j;
          break;
        }
      }
      if (close < 0) continue;

      const foldable = fold !== "";
      const tag = foldable ? "details" : "div";
      t[i].tag = tag;
      t[close].tag = tag;
      t[i].attrJoin("class", `callout callout-${type}`);
      t[i].attrSet("data-callout", raw.toLowerCase());
      if (fold === "+") t[i].attrSet("open", "");

      const titleOpen = new state.Token("note62_callout_title_open", foldable ? "summary" : "div", 1);
      titleOpen.block = true;
      titleOpen.attrSet("class", "callout-title");
      const titleInline = new state.Token("inline", "", 0);
      titleInline.content = title;
      titleInline.children = [];
      titleInline.block = true;
      titleInline.map = p.map;
      const titleClose = new state.Token("note62_callout_title_close", foldable ? "summary" : "div", -1);
      titleClose.block = true;

      const body = new state.Token("note62_callout_body_open", "div", 1);
      body.block = true;
      body.attrSet("class", "callout-content");
      const bodyClose = new state.Token("note62_callout_body_close", "div", -1);
      bodyClose.block = true;

      if (rest.trim() !== "") {
        inl.content = rest;
        // the header line is the title now: what remains of the paragraph starts on the line after it
        if (p.map) p.map = [p.map[0] + 1, p.map[1]];
        t.splice(i + 1, 0, titleOpen, titleInline, titleClose, body);
        // after the splice the close token moved by 4
        t.splice(close + 4, 0, bodyClose);
      } else {
        // drop the first paragraph (open, inline, close) – it only held the header line
        t.splice(i + 1, 3, titleOpen, titleInline, titleClose, body);
        t.splice(close + 1, 0, bodyClose);
      }
    }
  });

  md.renderer.rules.note62_callout_title_open = (tokens, idx, _o, _e, self) => self.renderToken(tokens, idx, _o);
  md.renderer.rules.note62_callout_title_close = (tokens, idx, _o, _e, self) => self.renderToken(tokens, idx, _o);
  md.renderer.rules.note62_callout_body_open = (tokens, idx, _o, _e, self) => self.renderToken(tokens, idx, _o);
  md.renderer.rules.note62_callout_body_close = (tokens, idx, _o, _e, self) => self.renderToken(tokens, idx, _o);
}
