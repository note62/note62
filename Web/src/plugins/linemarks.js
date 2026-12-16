// Where each line of a paragraph is in the source (docs/04, "Výběr a vstup do editace"). The text of a block is parsed
// from its source text, so the source line of any place in it is the number of line breaks of that text before the
// place, whatever token swallowed some of them (a comment, a code span, a link or a formula over lines, which markdown-it
// turns into a space). An inline rule, run where every token starts, counts them in the position the parser is at and,
// where the line changes, leaves an empty `<span class="nl" data-nl="N">`: N is the number of lines since the first line
// of the block (`data-line`), which the page reads instead of counting the line breaks it draws. Numbers relative to the
// block stay right when the page shifts the lines of a block (`preview-doc.js`).
//
// The block starts where its text does: lines taken by a comment in front of the text move `data-line` of the element
// that shows it (the paragraph, or the item of a tight list, whose paragraph is not drawn).

/** Does the token show something (not only white space or a line break)? */
function isShown(token) {
  if (token.type === "text") return token.content.trim() !== "";
  return token.type !== "softbreak" && token.type !== "hardbreak";
}

/** The inline rule: counts the line breaks of the source up to the position of the parser and marks a new line. */
function lineRule(state, silent) {
  if (silent) return false;
  const src = state.src;
  const pos = state.pos;
  let from = state.note62Scanned || 0;
  let lines = state.note62Lines || 0;
  if (pos < from) {
    from = 0;
    lines = 0;
  }
  for (let k = src.indexOf("\n", from); k !== -1 && k < pos; k = src.indexOf("\n", k + 1)) lines++;
  state.note62Scanned = pos;
  state.note62Lines = lines;
  if (lines > (state.note62Marked || 0)) {
    state.note62Marked = lines;
    state.push("note62_line", "", 0).meta = { rel: lines };
  }
  return false; // it consumes nothing: the other rules go on at the same position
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
        out.push(child);
        if (!shown && isShown(child)) shown = true;
      }
      inline.children = out;
      if (shift > 0 && !nested) moveStart(t, i, shift);
    }
  });
}
