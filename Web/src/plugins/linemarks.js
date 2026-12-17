// Where each line of a paragraph is in the source (docs/04, "Výběr a vstup do editace"). The text of a block is parsed
// from its source text, so the source line of any place in it is the number of line breaks of that text before the
// place, whatever token swallowed some of them (a comment, a link or a formula over lines; a code span turns them into
// spaces). An inline rule, run where every token starts, looks at the position the parser is at and, where the line
// changes, leaves an empty `<span class="nl" data-nl="N">`: N is the number of lines since the first line of the block
// (`data-line`), which the page reads instead of counting the line breaks it draws. Numbers relative to the block stay
// right when the page shifts the lines of a block (`preview-doc.js`).
//
// A token that keeps the text of several lines in one string (`code_inline`) gets its marks inside the text: the
// renderer cuts the text where the lines change. Other tokens do not hold text across lines: `text` ends at a line
// break, a formula and raw HTML are not drawn as lines of text.
//
// The block starts where its text does: lines taken by a comment in front of the text move `data-line` of the element
// that shows it (the paragraph, or the item of a tight list, whose paragraph is not drawn).

/** Does the token show something (not only white space or a line break)? */
function isShown(token) {
  if (token.type === "text") return token.content.trim() !== "";
  return token.type !== "softbreak" && token.type !== "hardbreak";
}

/** The offsets of the line breaks of the source of the block, found once for the whole block. */
function lineBreaks(state) {
  if (!state.note62Breaks) {
    const breaks = [];
    for (let k = state.src.indexOf("\n"); k !== -1; k = state.src.indexOf("\n", k + 1)) breaks.push(k);
    state.note62Breaks = breaks;
  }
  return state.note62Breaks;
}

/** The number of line breaks before `pos`: a binary search in the offsets. */
function linesBefore(breaks, pos) {
  let lo = 0;
  let hi = breaks.length;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (breaks[mid] < pos) lo = mid + 1;
    else hi = mid;
  }
  return lo;
}

/**
 * The one place where a line is marked: true when `line` is a line the page has not been told yet, and so remembers it.
 * Whatever marks a line (the rule at a token, the text of a code span) asks it, so that two marks for the same line
 * never follow each other.
 */
function newLine(state, line) {
  if (line <= (state.note62Marked || 0)) return false;
  state.note62Marked = line;
  return true;
}

/** The inline rule: counts the line breaks of the source up to the position of the parser and marks a new line. */
function lineRule(state, silent) {
  if (silent) return false;
  const lines = linesBefore(lineBreaks(state), state.pos);
  if (newLine(state, lines)) state.push("note62_line", "", 0).meta = { rel: lines };
  return false; // it consumes nothing: the other rules go on at the same position
}

/**
 * The code span rule of markdown-it, with the lines it spans noted on its token: `meta.breaks` is where in the shown
 * content (line breaks are spaces there, and one space at each end is dropped when both are) a later line begins.
 */
function codeSpanRule(original) {
  return (state, silent) => {
    const start = state.pos;
    const done = original(state, silent);
    if (!done || silent) return done;
    const token = state.tokens[state.tokens.length - 1];
    const source = state.src.slice(start, state.pos);
    if (!token || token.type !== "code_inline" || !source.includes("\n")) return done;
    const ticks = /^`+/.exec(source)[0].length;
    const inner = source.slice(ticks, source.length - ticks);
    const trimmed = /^ (.+) $/.test(inner.replace(/\n/g, " ")) ? 1 : 0;
    const breaks = lineBreaks(state);
    token.meta = { breaks: [] };
    for (let i = inner.indexOf("\n"); i !== -1; i = inner.indexOf("\n", i + 1)) {
      const at = i + 1 - trimmed;
      const rel = linesBefore(breaks, start + ticks + i + 1);
      // a break before the first character is inside the span (its first space is dropped): the mark goes before that
      // character. A break at the end of the text is not inside it: the rule at the next token marks that line
      if (at >= 0 && at < token.content.length && newLine(state, rel)) token.meta.breaks.push({ at, rel });
    }
    return done;
  };
}

/** The text of a code span with the marks of its lines in it. */
function renderCodeSpan(base, escape) {
  return (tokens, idx, options, env, self) => {
    const token = tokens[idx];
    const breaks = token.meta && token.meta.breaks;
    if (!breaks || breaks.length === 0) return base(tokens, idx, options, env, self);
    let html = "";
    let from = 0;
    for (const b of breaks) {
      html += escape(token.content.slice(from, b.at)) + `<span class="nl" data-nl="${b.rel}"></span>`;
      from = b.at;
    }
    return `<code${self.renderAttrs(token)}>${html}${escape(token.content.slice(from))}</code>`;
  };
}

/** The text of the inline token at `i` starts `shift` lines later than its block: the elements with its `data-line` move. */
function moveStart(t, i, shift) {
  const open = t[i - 1];
  if (!open || open.type !== "paragraph_open" || !open.map) return;
  const first = open.map[0];
  const start = Math.min(first + shift, open.map[1] - 1);
  open.map = [start, open.map[1]];
  if (!open.hidden) return;
  // the paragraph of a tight list item is not drawn: the item is the element of the text
  for (let j = i - 2; j >= 0; j--) {
    if (t[j].type === "list_item_open" && t[j].level === open.level - 1) {
      if (t[j].map && t[j].map[0] === first) t[j].map = [start, t[j].map[1]];
      return;
    }
  }
}

export default function lineMarksPlugin(md) {
  md.inline.ruler.before("text", "note62_line_marks", lineRule);
  const backticks = md.inline.ruler.__rules__.find((rule) => rule.name === "backticks");
  md.inline.ruler.at("backticks", codeSpanRule(backticks.fn));
  md.renderer.rules.code_inline = renderCodeSpan(md.renderer.rules.code_inline, md.utils.escapeHtml);
  md.renderer.rules.note62_line = (tokens, idx) => `<span class="nl" data-nl="${tokens[idx].meta.rel}"></span>`;

  md.core.ruler.after("inline", "note62_line_marks", (state) => {
    const nested = !!(state.env && state.env.nested); // an embedded note has lines of its own
    // the marks are for the page that is read in (`lineMarks`); an embedded note and a plain render have none
    const keep = !nested && !!(state.env && state.env.lineMarks);
    const t = state.tokens;
    for (let i = 0; i < t.length; i++) {
      const inline = t[i];
      if (inline.type !== "inline" || !inline.children || inline.children.length === 0) continue;
      let shift = 0; // lines before the text that is shown
      let shown = false;
      const out = [];
      for (const child of inline.children) {
        if (child.type === "note62_line") {
          if (!shown) shift = child.meta.rel;
          else if (keep) {
            child.meta.rel -= shift;
            out.push(child);
          }
          continue;
        }
        if (child.type === "code_inline" && child.meta && child.meta.breaks) {
          if (keep) for (const b of child.meta.breaks) b.rel -= shift;
          else child.meta = null;
        }
        out.push(child);
        if (!shown && isShown(child)) shown = true;
      }
      inline.children = out;
      if (shift > 0 && !nested) moveStart(t, i, shift);
    }
  });
}
