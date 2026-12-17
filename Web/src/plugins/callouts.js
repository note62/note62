import { own } from "../util.js";
import { CALLOUT_ICONS } from "./callout-icons.js";

// Callouts: `> [!name]{.red.home}+- Title` (docs/02). Runs right after block parsing so the title and
// the rest of the first paragraph are still parsed by the inline rule.
// MarkdownKit has the same vocabulary (CalloutVocabulary.swift, compared in the tests).

export const CALLOUT_TYPES = ["note", "info", "tip", "success", "question", "warning", "danger", "bug", "example", "quote", "you", "agent"];

/** The palette of badges; a callout takes one of the colors from the `{…}` after its name. */
export const CALLOUT_COLORS = ["gray", "blue", "green", "yellow", "orange", "red", "purple"];

/** Default color and icon of each built-in type (a Lucide icon of CALLOUT_ICONS). */
export const CALLOUT_DEFAULTS = {
  note: ["blue", "pencil"],
  info: ["blue", "info"],
  tip: ["green", "lightbulb"],
  success: ["green", "circle-check"],
  question: ["yellow", "circle-help"],
  warning: ["orange", "triangle-alert"],
  danger: ["red", "zap"],
  bug: ["red", "bug"],
  example: ["purple", "list"],
  quote: ["gray", "quote"],
  you: ["blue", "user"],
  agent: ["purple", "bot"],
};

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

/** Maps any written name to one of CALLOUT_TYPES; another name is a callout with its own name and becomes `note`. */
export function resolveCalloutType(raw) {
  const t = raw.toLowerCase();
  if (CALLOUT_TYPES.includes(t)) return { type: t, known: true };
  const alias = own(CALLOUT_ALIASES, t);
  if (alias) return { type: alias, known: true };
  return { type: "note", known: false };
}

// `[!name]{attributes}±` followed by a space, a tab or the line end. The name is any text without `]`.
const HEAD = /^\[!([^\]\n]*)\](?:\{([^{}\n]*)\})?([+-])?(?:[ \t]+([^\n]*))?(?:\n([\s\S]*))?$/;

/** The color and the icon named by the classes of `{.red.home}`; an unknown class is ignored, the first of each kind wins. */
export function parseCalloutAttributes(text) {
  let color = "";
  let icon = "";
  for (const word of text.split(/[ \t]+/)) {
    if (!word.startsWith(".")) continue;
    for (const name of word.split(".")) {
      if (!color && CALLOUT_COLORS.includes(name)) color = name;
      else if (!icon && own(CALLOUT_ICONS, name)) icon = name;
    }
  }
  return { color, icon };
}

const SVG_OPEN =
  '<svg class="callout-icon" width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" ' +
  'stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">';

/** The markup of an icon of CALLOUT_ICONS. */
export function calloutIconSvg(name) {
  return SVG_OPEN + CALLOUT_ICONS[name] + "</svg>";
}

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

      const name = m[1].trim();
      if (!name) continue;
      const fold = m[3] || "";
      const { type, known } = resolveCalloutType(name);
      const rest = m[5] === undefined ? "" : m[5];
      const written = m[4] === undefined ? "" : m[4].trim();
      let title = written;
      if (!title) title = known ? own(labels, "callout." + type) || cap(type) : name;

      // `{…}` right behind the name: only the icon it names is shown (none for `{}`); without it a built-in type
      // has its default icon and a custom name none. The color is the one it names or the default of the type.
      const attrs = m[2] === undefined ? null : parseCalloutAttributes(m[2]);
      const [defaultColor, defaultIcon] = CALLOUT_DEFAULTS[type];
      const color = (attrs && attrs.color) || defaultColor;
      const icon = attrs ? attrs.icon : known ? defaultIcon : "";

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
      t[i].attrSet("data-callout", name.toLowerCase());
      t[i].attrSet("data-callout-color", color);
      if (fold === "+") t[i].attrSet("open", "");

      const titleOpen = new state.Token("note62_callout_title_open", foldable ? "summary" : "div", 1);
      titleOpen.block = true;
      titleOpen.attrSet("class", "callout-title");
      if (icon) titleOpen.meta = { icon };
      // a title that the note does not write is the name of the type, which the page makes up (`data-generated`)
      if (!written) titleOpen.attrSet("data-generated", "");
      const titleInline = new state.Token("inline", "", 0);
      titleInline.content = title;
      titleInline.children = [];
      titleInline.block = true;
      titleInline.map = p.map;
      // a title that the note does not write is not in the source
      titleInline.note62NoPosition = !written;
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
        if (p.map) inl.map = [...p.map];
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

  md.renderer.rules.note62_callout_title_open = (tokens, idx, o, _e, self) => {
    const icon = tokens[idx].meta && tokens[idx].meta.icon;
    return self.renderToken(tokens, idx, o) + (icon ? calloutIconSvg(icon) : "");
  };
  md.renderer.rules.note62_callout_title_close = (tokens, idx, _o, _e, self) => self.renderToken(tokens, idx, _o);
  md.renderer.rules.note62_callout_body_open = (tokens, idx, _o, _e, self) => self.renderToken(tokens, idx, _o);
  md.renderer.rules.note62_callout_body_close = (tokens, idx, _o, _e, self) => self.renderToken(tokens, idx, _o);
}
