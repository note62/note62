// Where each line of a paragraph is in the source (docs/04, "Výběr a vstup do editace"). A line break of the source is a
// `softbreak` or a `hardbreak` of the inline text, but the renderer cannot count on that: a `%% comment %%` over several
// lines takes its line breaks with it. So every place where the text goes on a later source line is marked with an
// empty `<span class="nl" data-nl="N">`, N being the number of lines since the first line of the block (`data-line`),
// which the page reads instead of counting the line breaks it draws. Numbers relative to the block stay right when the
// page shifts the lines of a block (`preview-doc.js`).

/** Does the token show something (not only a comment or white space)? */
function isShown(token) {
  if (token.type === "note62_comment") return false;
  if (token.type === "text") return token.content.trim() !== "";
  return token.type !== "softbreak" && token.type !== "hardbreak";
}

export default function lineMarksPlugin(md) {
  md.renderer.rules.note62_line = (tokens, idx) => `<span class="nl" data-nl="${tokens[idx].meta.rel}"></span>`;

  md.core.ruler.after("inline", "note62_line_marks", (state) => {
    if (state.env && state.env.nested) return; // an embedded note has lines of its own
    const t = state.tokens;
    for (let i = 0; i < t.length; i++) {
      const inline = t[i];
      if (inline.type !== "inline" || !inline.children || inline.children.length === 0) continue;
      let rel = 0; // lines since the first shown line
      let leading = 0; // lines of comments before anything is shown
      let shown = false;
      const out = [];
      // only where the host asks for them (`lineMarks`: the page that is read in, an embedded note never)
      const mark = () => {
        if (!(state.env && state.env.lineMarks)) return;
        const tok = new state.Token("note62_line", "", 0);
        tok.meta = { rel };
        out.push(tok);
      };
      for (const child of inline.children) {
        out.push(child);
        if (child.type === "note62_comment") {
          if (shown) {
            rel += child.meta.lines;
            mark();
          } else leading += child.meta.lines;
        } else if (child.type === "softbreak" || child.type === "hardbreak") {
          rel++;
          mark();
        } else if (isShown(child)) shown = true;
      }
      inline.children = out;
      // the paragraph starts where its text does, not at the comment in front of it
      const open = t[i - 1];
      if (leading > 0 && open && open.type === "paragraph_open" && open.map) {
        open.map = [Math.min(open.map[0] + leading, open.map[1] - 1), open.map[1]];
      }
    }
  });
}
